import MapKit
import SwiftUI

/// The reveal of a guessed round. The guesser's runs from the guess to where the
/// photo was taken, and the sender's the other way, from the real spot to the
/// partner's guess, so each partner finds out where the other one was.
/// The photo slides away and the map fills the screen. The first pin pulses, the
/// camera zooms out, a gold line draws to the other spot, its pin drops at the line's
/// end, and the camera flies down close to it while the distance counts up. Then the verdict
/// lands and the photo comes back with the place and the date. A guess still on its
/// way holds the first frame until the server answers with the real spot.
struct GuessMySpotRevealView: View {
    @Bindable var viewModel: GuessMySpotViewModel

    @State private var timeline = GuessMySpotRevealTimeline()
    @State private var camera: MapCameraPosition = GuessMySpotCamera.world
    @State private var controlsFrame: CGRect = .zero
    @State private var distanceHeight: CGFloat = 0
    /// The whole map on the screen, under the top room and the card too.
    @State private var mapFrame: CGRect = .zero
    /// The safe area under the map, which the map draws on through. See `GuessMySpotMap.drawnFrame`.
    @State private var bottomInset: CGFloat?
    /// The safe area over the map, under the top bar, which MapKit's own view reaches up into.
    @State private var topInset: CGFloat = 0
    /// The screen's side margin. The controls take it as padding, because with container margins
    /// `ViewThatFits` measured the card at the full width, and a title on two lines pushed the button out.
    @State private var sideMargin: CGFloat = 0
    @State private var hasPlacedCamera = false
    @State private var preloader = GuessMySpotMapPreloader()
    @State private var hasPreloaded = false
    /// Each flight's end, worked out once with its stops, so a flight starts without
    /// asking MapKit again and flies the exact views that were loaded.
    @State private var flightEnds: [GuessMySpotRevealTimeline.Camera: MapCameraPosition] = [:]
    /// The camera flight in progress, stepped once a frame.
    @State private var flight: Task<Void, Never>?
    /// Satellite for the whole reveal. Where its images are still loading, satellite
    /// shows a soft picture where the standard map shows gray, and a switch partway
    /// would drop the images the map has loaded. The settled map's button can turn it back.
    @State private var isSatellite = true
    /// The pin or pins the settled map shows, for the buttons beside the distance.
    @State private var focus: GuessMySpotRevealCameraButtons.Focus?
    /// The settled card shows only the scores, so the map has nearly the whole screen.
    @State private var isCardCollapsed = false
    /// The last tap anywhere on the reveal, for the card, which lets touches through to the map.
    @State private var tap: GuessMySpotRevealTap?
    @AccessibilityFocusState private var isTitleFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var round: RemoteGuessMySpotRound? { viewModel.round }

    private var isHeld: Bool { viewModel.phase == .reveal(isHeld: true) }

    private var mapSize: CGSize { mapFrame.size }
    private var controlsHeight: CGFloat { isHeld ? 0 : controlsFrame.height }

    /// How tall the map draws, past its frame at the bottom.
    private var drawnHeight: CGFloat {
        GuessMySpotMap.drawnFrame(mapFrame, bottomInset: bottomInset ?? 0).height
    }

    /// A wide screen keeps the guess screen's columns: the photo and then the card
    /// on the left, and the camera frames the map to their right. The same test as
    /// `GuessMySpotSplitLayout`, so the reveal matches the screen before it.
    private var isWide: Bool {
        mapSize.width >= 700 && mapSize.width > mapSize.height
    }

    private var isSender: Bool { round?.senderUserID == viewModel.currentUserID }

    /// Where the camera looks, from the map's size and the room the bars and the card leave now.
    private var framing: GuessMySpotRevealFraming {
        GuessMySpotRevealFraming(
            guess: round?.guess,
            spot: round?.spot,
            isSender: isSender,
            mapSize: mapSize,
            drawnHeight: drawnHeight,
            topInset: topInset,
            distanceHeight: distanceHeight,
            controlsHeight: controlsHeight,
            isWide: isWide
        )
    }

    private var plan: GuessMySpotRevealPlan? {
        guard let distance = round?.knownDistance else { return nil }
        return GuessMySpotRevealPlan(
            verdict: GuessMySpotRules.verdict(distanceMeters: distance),
            distanceMeters: distance,
            points: round?.knownPoints ?? GuessMySpotRules.points(distanceMeters: distance)
        )
    }

    var body: some View {
        // A tap anywhere skips to the settled result. It is a shortcut, and the buttons stay.
        // Once settled, the card gets the tap, since only its buttons take touches themselves.
        ZStack(alignment: .top) {
            map
            GuessMySpotRevealPhoto(image: viewModel.roundPhoto, isAway: timeline.photoAway, isWide: isWide)
            GuessMySpotRevealHeader(
                viewModel: viewModel,
                timeline: timeline,
                finalDistance: plan?.distanceMeters,
                isWide: isWide,
                focus: focus,
                distanceHeight: $distanceHeight,
                onSelect: select
            )
            .partnerOverlayRegion(.avoid)
        }
        .overlay(alignment: .bottom) { controls }
        .overlay {
            // Over the whole screen, so the petals are not clipped to the card.
            if let start = timeline.bloomStart {
                GamePetalBloom(
                    start: start,
                    seed: round?.id.uuidString ?? "",
                    origin: bloomOrigin,
                    intensity: 3
                )
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
        .simultaneousGesture(SpatialTapGesture(coordinateSpace: .global).onEnded { value in
            if timeline.canSkip {
                timeline.skip()
            } else if controlsFrame.contains(value.location) {
                tap = GuessMySpotRevealTap(location: value.location)
            }
        })
        .onAppear(perform: placeFirstCamera)
        .onChange(of: plan, initial: true) { beginIfNeeded() }
        .onChange(of: timeline.camera) { _, stage in
            if !timeline.cardShown { moveCamera(to: stage) }
        }
        .onChange(of: reduceMotion) { _, reduced in
            guard reduced, timeline.hasBegun else { return }
            cancelFlights()
            timeline.stop()
        }
        // A tap can settle the reveal while the camera still flies down. It lands at once
        // then, so the flight never moves the map under the partner's own pan.
        .onChange(of: timeline.cardShown) { _, shown in
            guard shown else { return }
            cancelFlights()
            moveCamera(to: timeline.camera)
            // Reduce Motion settles on both pins when they fit above the card. Otherwise
            // on the pin that dropped, the partner's.
            focus = timeline.camera == .overview && framing.settledOverview()?.fits != false ? .both : .partner
        }
        .onChange(of: camera.positionedByUser) { _, byUser in
            if byUser { focus = nil }
        }
        // The card collapsed or expanded: the pin or pins frame again in the room it leaves.
        // Both pins that don't fit above the expanded card stay where they are, and the
        // button turns on again, so a tap collapses the card again.
        .onChange(of: controlsHeight) {
            guard timeline.cardShown, let focus else { return }
            if focus == .both, !isCardCollapsed, framing.settledOverview()?.fits == false {
                self.focus = nil
                return
            }
            show(focus)
        }
        .onChange(of: timeline.verdict) { _, verdict in
            guard verdict != nil else { return }
            viewModel.revealSettled()
            announce()
            if UIAccessibility.isVoiceOverRunning { isTitleFocused = true }
        }
        .onDisappear {
            cancelFlights()
            timeline.stop()
        }
        .accessibilityIdentifier("guessMySpot.reveal")
    }

    /// The map's room at the top for the distance capsule and for a pin's drop.
    static let topRoom: CGFloat = 110
    /// The settled map's room at the top for the camera buttons.
    static let buttonsRoom: CGFloat = 60
    /// The card's column on a wide screen.
    static let cardColumn: CGFloat = PaeoniaSpacing.focusedContentWidth

    // MARK: Timeline

    private func beginIfNeeded() {
        guard !timeline.hasBegun else { return }
        guard let plan, !isHeld else {
            timeline.hold()
            return
        }
        timeline.begin(plan, reduceMotion: reduceMotion)
        preloadIfReady()
    }

    /// The first frame, placed once the map has its size. On the guesser's phone:
    /// the guess map as they left it, lined up with where it sat, when the guess pin
    /// is in it and it shows less than a continent. Then the two maps match under the
    /// fade. Otherwise the guess at about 300 km across. On the sender's phone: their
    /// own pin, the real spot, at about 60 km across.
    private func placeFirstCamera() {
        guard !hasPlacedCamera, mapSize != .zero, let guess = round?.guess else { return }
        if isSender {
            guard let spot = round?.spot else { return }
            camera = framing.framed(GuessMySpotCamera.around(spot, meters: 60_000))
        } else if let rect = viewModel.guessMapRect, let source = viewModel.guessMapFrame,
                  rect.width < MKMapSize.world.width * 40 / 360, rect.contains(MKMapPoint(guess.location)) {
            camera = GuessMySpotCamera.continuing(rect, from: source, to: mapFrame)
        } else {
            camera = framing.framed(GuessMySpotCamera.around(guess, meters: 300_000))
        }
        hasPlacedCamera = true
    }

    // MARK: Map

    private var map: some View {
        GuessMySpotMap(
            position: $camera,
            pins: pins,
            line: line,
            isInteractive: timeline.cardShown,
            showsSatelliteButton: timeline.cardShown,
            accessibilityValue: .guessMySpotMapPinDropped,
            satellite: $isSatellite,
            // Only a map with realistic elevation draws the globe. See `GuessMySpotGlobe`.
            elevation: .realistic
        )
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: {
            bottomInset = $0
            preloadIfReady()
        }
        .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { topInset = $0 }
        .onGeometryChange(for: CGFloat.self) {
            $0.contentMargins(for: .container, edges: .leading).leading
        } action: { sideMargin = $0 }
        .onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .global)
        } action: {
            mapFrame = $0
            placeFirstCamera()
            preloadIfReady()
        }
        .accessibilityHidden(!timeline.cardShown)
    }
}

// MARK: - Card

extension GuessMySpotRevealView {
    /// The ordinary card lets pans reach the map. Only a card that cannot fit takes a scroll gesture.
    private var controls: some View {
        let room = max(Self.topRoom, distanceHeight) + GuessMySpotPin.height + PaeoniaSpacing.space16
        let minimumControls = PaeoniaSpacing.buttonHeight * 2 + PaeoniaMapAttribution.height + PaeoniaSpacing.space16
        let mapRoom = isWide ? Self.buttonsRoom : min(room, max(0, mapSize.height - minimumControls))
        return ViewThatFits(in: .vertical) {
            controlsContent.fixedSize(horizontal: false, vertical: true)
            ScrollView {
                controlsContent
            }
            .scrollIndicators(.hidden)
            .scrollBounceBehavior(.basedOnSize)
        }
        .padding(.horizontal, sideMargin)
        .padding(.vertical, PaeoniaSpacing.space8)
        .padding(.bottom, PaeoniaMapAttribution.height)
        .frame(maxWidth: Self.cardColumn)
        .partnerOverlayRegion(.avoid)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: {
            controlsFrame = $0
            preloadIfReady()
        }
        .padding(.top, mapRoom)
        .frame(maxWidth: .infinity, alignment: isWide ? .leading : .center)
        .allowsHitTesting(timeline.cardShown || isHeld)
    }

    private var controlsContent: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            card
            actions
        }
    }

    private var card: some View {
        Group {
            if isHeld {
                if viewModel.sendState.isHeldOnPhone {
                    GuessMySpotHeldLine(viewModel: viewModel)
                }
            } else if let plan {
                GuessMySpotResultCard(
                    round: round,
                    plan: plan,
                    image: viewModel.roundPhoto,
                    isSender: isSender,
                    viewModel: viewModel,
                    countedPoints: timeline.countedPoints,
                    isTitleFocused: $isTitleFocused,
                    isCollapsed: isCardCollapsed,
                    tap: tap,
                    onToggle: cardToggle
                )
                    // A short fade under the rise, so the card lands rather than cuts in.
                    .animation(PaeoniaMotion.stateChange) { $0.opacity(timeline.cardShown ? 1 : 0) }
                    .offset(y: timeline.cardShown || reduceMotion ? 0 : PaeoniaSpacing.space32)
                    .accessibilityHidden(!timeline.cardShown)
            }
        }
    }

    /// Collapses or expands the card, once it is up.
    private var cardToggle: (() -> Void)? {
        guard timeline.cardShown else { return nil }
        return {
            PaeoniaHaptics.selection()
            toggleCard()
        }
    }

    private func toggleCard() {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.cardReveal) {
            isCardCollapsed.toggle()
        }
    }

    // MARK: Actions

    @ViewBuilder
    private var actions: some View {
        let isShown = (isHeld && viewModel.sendState.isHeldOnPhone) || timeline.cardShown
        Button {
            PaeoniaHaptics.gameContinued()
            viewModel.continueFromReveal()
        } label: {
            GameContinueLabel(
                title: isSender ? .guessMySpotHandoffContinue : .guessMySpotHandoffSend,
                partnerName: viewModel.participants.partnerName,
                continuation: viewModel.continuation
            )
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle())
        .opacity(isShown ? 1 : 0)
        .offset(y: isShown || reduceMotion ? 0 : 12)
        .allowsHitTesting(isShown)
        .accessibilityHidden(!isShown)
        .accessibilityIdentifier("guessMySpot.reveal.continue")
    }
}

// MARK: Distance

extension GuessMySpotRevealView {
    /// A camera button. Out to both pins always collapses the card first, so they get
    /// nearly the whole screen, and its new height frames them.
    private func select(_ focus: GuessMySpotRevealCameraButtons.Focus) {
        if focus == .both, !isCardCollapsed {
            self.focus = focus
            toggleCard()
            return
        }
        show(focus)
    }

    /// Moves the settled map to a button's pin, or out to both pins.
    private func show(_ focus: GuessMySpotRevealCameraButtons.Focus) {
        guard let round, let guess = round.guess, let spot = round.spot else { return }
        let position: MapCameraPosition? = switch focus {
        case .both: framing.settledOverview()?.position
        // The real spot is the sender's pin.
        case .mine where isSender, .partner where !isSender:
            framing.framed(GuessMySpotCamera.landing(on: spot, guess: guess))
        case .mine, .partner: framing.framed(GuessMySpotCamera.landing(on: guess, guess: spot))
        }
        guard let position else { return }
        self.focus = focus
        flight?.cancel()
        // ponytail: MapKit's own animation, which may show gray squares on a long hop.
        // If it does, step the camera along GuessMySpotFlight as the reveal does.
        withAnimation(reduceMotion ? nil : PaeoniaMotion.standardCurve(duration: 1)) { camera = position }
    }
}

// MARK: Camera flights and map images

extension GuessMySpotRevealView {
    private func cancelFlights() {
        flight?.cancel()
        flight = nil
        preloader.cancel()
    }

    /// Reduce Motion settles on both pins, with the card already up. Pins too far
    /// apart to show above it settle on the pin that dropped, as the reveal ends.
    private func settleOnOverview() {
        guard let overview = framing.settledOverview() else { return }
        if overview.fits {
            camera = overview.position
        } else if let landing = framing.target(for: .landed) {
            camera = landing
        }
    }

    /// Flies along `GuessMySpotFlight` instead of with a SwiftUI animation, which
    /// MapKit runs its own way. See `GuessMySpotFlight`.
    private func moveCamera(to stage: GuessMySpotRevealTimeline.Camera) {
        flight?.cancel()
        if timeline.cardShown, stage == .overview {
            settleOnOverview()
            return
        }
        let preloaded = timeline.cardShown ? nil : flightEnds[stage]
        guard let target = preloaded ?? framing.target(for: stage) else { return }
        guard !reduceMotion, !timeline.cardShown, let path = framing.path(from: camera, to: target) else {
            camera = target
            return
        }
        let duration = stage == .landed ? timeline.schedule.landDuration : timeline.schedule.zoomOutDuration
        flight = Task {
            let began = CACurrentMediaTime()
            while !Task.isCancelled {
                let time = await GuessMySpotFrameClock.nextFrame()
                guard !Task.isCancelled else { return }
                let fraction = min(1, max(0, time - began) / duration)
                guard fraction < 1 else { break }
                let eased = stage == .landed ? GuessMySpotFlight.easedDown(fraction) : GuessMySpotFlight.eased(fraction)
                camera = path(eased)
            }
            guard !Task.isCancelled else { return }
            camera = target
        }
    }

    /// Draws every stop of both flights off screen while the reveal builds up
    /// (`MKMapSnapshotter`), which puts their images in the phone's storage, from
    /// where the map reads them faster than over the network. The reveal never
    /// waits for them. The stops must be the exact views the camera passes, so
    /// this waits for the map's size and the card's height.
    private func preloadIfReady() {
        guard !hasPreloaded, !reduceMotion, timeline.hasBegun, !timeline.isSettled, timeline.camera == .start,
              hasPlacedCamera, mapSize != .zero, bottomInset != nil, controlsHeight > 0,
              let start = camera.rect,
              let overview = framing.target(for: .overview),
              let landing = framing.target(for: .landed)
        else { return }
        hasPreloaded = true
        flightEnds = [.overview: overview, .landed: landing]
        let size = CGSize(width: mapSize.width, height: max(mapSize.height, drawnHeight))
        let overviewStops = framing.stops(from: .rect(start), to: overview)
        let landingStops = framing.stops(from: overview, to: landing)
        preloader.loadFlights(
            overview: overviewStops.map(framing.drawn), landing: landingStops.map(framing.drawn), size: size
        )
    }
}

// MARK: Verdict

extension GuessMySpotRevealView {
    /// Where the dropped pin stands on screen once the camera landed: the middle of the
    /// map the card leaves, above it or on a wide screen to its right.
    private var bloomOrigin: UnitPoint {
        guard mapSize.height > Self.topRoom, mapSize.width > Self.cardColumn else { return UnitPoint(x: 0.5, y: 0.3) }
        let framed = mapSize.height - Self.topRoom
        if isWide {
            return UnitPoint(
                x: (Self.cardColumn + (mapSize.width - Self.cardColumn) / 2) / mapSize.width,
                y: (Self.topRoom + framed / 2) / mapSize.height
            )
        }
        return UnitPoint(x: 0.5, y: (Self.topRoom + max(0, framed - controlsHeight) / 2) / mapSize.height)
    }

    private func announce() {
        guard let plan else { return }
        let distance = GuessMySpotText.distance(plan.distanceMeters)
        let verdict = String(localized: GuessMySpotResultCard.title(
            for: plan.verdict,
            isSender: isSender,
            partnerName: viewModel.partnerName
        ))
            .trimmingCharacters(in: .punctuationCharacters)
        let points = GuessMySpotText.number(plan.points)
        var text = isSender
            ? String(localized: .guessMySpotRevealAnnouncementSender(viewModel.partnerName, distance, verdict, points))
            : String(localized: .guessMySpotRevealAnnouncementGuesser(distance, verdict, points))
        if let place = round?.placeName {
            text = String(localized: .guessMySpotRevealAnnouncementPlace(place)) + " " + text
        }
        AccessibilityNotification.Announcement(text).post()
    }
}

// MARK: Pins and line

extension GuessMySpotRevealView {
    private var pins: [GuessMySpotMap.Pin] {
        guard let round, let guess = round.guess else { return [] }
        let guessPin = GuessMySpotMap.Pin(
            id: "guess", coordinate: guess, style: viewModel.style(of: round.guesserUserID)
        )
        let spotPin = round.spot.map {
            GuessMySpotMap.Pin(id: "spot", coordinate: $0, style: viewModel.style(of: round.senderUserID))
        }
        return timeline.pins(guess: guessPin, spot: spotPin, isSender: isSender)
    }

    private var line: GuessMySpotMap.Line? {
        guard let ends = framing.ends else { return nil }
        return timeline.line(from: ends.from, to: ends.to, isFar: plan?.verdict == .far)
    }
}
