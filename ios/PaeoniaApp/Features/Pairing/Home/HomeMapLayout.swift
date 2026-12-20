import CoreLocation
import SwiftUI

/// Home with the couple's map as its header. The map fades on behind the cards,
/// both avatars sit on it with their stories and notes, and the cards follow in one plain
/// scroll view. The mark and the streak stay at the top in a bar that turns to glass once
/// the cards scroll under it, like a navigation bar. Without both locations, the avatars
/// sit in a row instead, with why there is no map below them and the world faintly behind
/// them. That is the same map, so it flies in from the world once both places arrive.
///
/// One view covers both, so the stories strip keeps its place when the map comes or goes,
/// and a story or note the person is writing stays open.
struct HomeMapLayout<Header: View, Sheet: View, Footer: View>: View {
    let mapState: CoupleMapState
    let partnerName: String
    let stories: StoriesViewModel?
    let storyPeople: StoryPeople?
    let hearts: HeartsViewModel?
    let mapTiles: HomeMapTileStatus
    let onPromptCurrentLocation: () -> Void
    let onRefresh: () async -> Void
    /// How wide the column of cards over the map's leading side is, on a wide iPad, where the
    /// map fills the screen. Nil puts the cards under the map, as on the phone.
    var cardsColumnWidth: CGFloat?
    let leavesRoomForCards: Bool
    let gameLeft: Bool
    @Binding var mapIsVisible: Bool
    /// The bar's row, which places what the map shows in the bar, if anything, between its buttons.
    @ViewBuilder let header: (AnyView?) -> Header
    @ViewBuilder let sheet: Sheet
    @ViewBuilder let footer: Footer

    let avatarSize: Double = 72
    /// The kind of notice the person said "Not now" to. It shows again once the reason
    /// for having no map changes.
    @AppStorage("home.locationNotice.dismissed") private var dismissedNotice = ""
    @Environment(\.avatarStyling) var avatarStyling
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.launchContentRevealed) private var launchContentRevealed
    @Environment(LaunchMapFlight.self) private var launchMapFlight: LaunchMapFlight?
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAtTop = true
    @State var topBarHeight = Self.headerHeight
    @State private var scrollingBarHeight: CGFloat?
    @State var compass = PartnerCompass()
    @State private var flights = HeartFlights()
    /// Changes on every frame the camera moves, so only the views that place things on the
    /// map read it, not this body.
    @State private var camera = HomeMapCamera()
    @State private var mapLocations: HomeMapLocations?
    @State var markerMeasurements = StoryMarkerMeasurements()
    @State var explorer = HomeMapExplorer()
    @State var isShowingMapDetails = false
    @State private var isNoteOpen = false
    /// Where the cards start, in the page's coordinates, so the world preview fades out above them.
    @State var cardsTop: CGFloat = 0
    /// The map showed the world before the couple arrived, so it fades in from there.
    @State var previewedMap = false
    /// A successful endpoint check lets MapLibre start again. Keep the
    /// existing map under the portraits until the replacement has drawn.
    @State private var keepsAppleMap = false
    @State var appleMotion = HomeAppleMap.Motion()

    /// Both places, while there is a map to show.
    private var couple: HomeMapCouple? {
        guard case let .ready(current, partner, wasStale) = mapState else { return nil }
        return HomeMapCouple(
            current: current,
            partner: partner,
            currentCoordinate: mapLocations?.current ?? current.coordinate,
            partnerCoordinate: mapLocations?.partner ?? partner.coordinate,
            partnerWasStaleAtLastRefresh: wasStale
        )
    }

    var body: some View {
        // A distance change can arrive during a swipe. The bar can update
        // now, but wait to resize the offscreen map until scrolling stops.
        let barHeight = mapIsVisible ? topBarHeight : scrollingBarHeight ?? topBarHeight
        return GeometryReader { geo in
            let couple = couple
            let screen = HomeMapScreen(
                geo: geo,
                additionalHeaderHeight: max(barHeight - Self.headerHeight, 0),
                cardsColumnEnd: cardsColumnWidth
            )
            // The first sizing pass has zero width, a sliver at the leading edge. Build the
            // page only once it has its real size. A scroll view that already exists would
            // otherwise grow out of that sliver, sliding in from the side, whenever an
            // animation runs at that moment.
            if screen.width > 0 {
                if let cardsColumnWidth {
                    columnPage(couple, screen, columnWidth: cardsColumnWidth)
                } else {
                    scrollPage(couple, screen)
                }
            }
        }
        // A taller note, a status pill or an extra line of large text can change the
        // minimum map height without a new location or a card arriving.
        .animation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange, value: markerMeasurements)
        .animation(reduceMotion || !mapIsVisible ? nil : PaeoniaMotion.homeLayoutChange, value: barHeight)
        .modifier(HomeMapReading(gameLeft: gameLeft, barHeight: barHeight, mapIsVisible: mapIsVisible))
        // A note's keyboard belongs to its clear cover, so Home's map and cards stay in place
        // behind it. No other keyboard is ignored. Ignoring one also drops the tab bar's inset,
        // and Home came back from a sheet's keyboard with that inset gone and its last cards
        // under the tab bar.
        .ignoresSafeArea(isNoteOpen ? .keyboard : [])
        .onPreferenceChange(HomeNoteIsOpenKey.self) { isNoteOpen = $0 }
        .onChange(of: hearts?.incomingBurst) { _, burst in
            // Hearts fly between the avatars wherever they can be sent. Otherwise only the
            // line in the bar tells the person.
            if let burst, couple != nil || canSendHearts {
                flights.receive(count: burst.flyingCount)
            }
        }
        .onChange(of: mapState, initial: true) { _, _ in
            retainMapLocations()
            if showsMapPreview {
                previewedMap = true
            } else if mapState == .loading {
                previewedMap = false
            }
        }
        .sheet(isPresented: $isShowingMapDetails) {
            if let couple {
                LocationMapDetails(
                    current: couple.current, partner: couple.partner, partnerName: partnerName,
                    partnerWasStaleAtLastRefresh: couple.partnerWasStaleAtLastRefresh
                )
            }
        }
    }

    /// The page in its scroll view, with the bar above it.
    private func scrollPage(_ couple: HomeMapCouple?, _ screen: HomeMapScreen) -> some View {
        ScrollView {
            VStack(spacing: 0) {
                // The page ends at the top of the tab bar, so the footer's first card starts
                // level with the bar, as wide as it, and the card under it peeks up below.
                page(couple, screen)
                    .fixedSize(horizontal: false, vertical: true)
                footer
                    .padding(.horizontal, screen.sideMargin)
                    .fixedSize(horizontal: false, vertical: true)
            }
            // Inside the scroll view, so scrolling moves no card in the extent's space.
            .sharesHomeTileExtent()
            .padding(.bottom, PaeoniaSpacing.space16)
            // A pinch can span the map and the cards below it.
            .homeMapGestures(explorer)
        }
        .scrollIndicators(.hidden)
        // Offline, the avatars move from where they wait for the map to their places.
        .animation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange, value: mapTiles.tiles)
        .refreshable {
            await onRefresh()
        }
        .onScrollPhaseChange { previous, phase in
            if previous == .idle { scrollingBarHeight = topBarHeight }
            if phase == .idle { scrollingBarHeight = nil }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top <= 1
        } action: { _, atTop in
            isAtTop = atTop
        }
        // When everything fits, there is nothing to scroll to, so the page stays still.
        .scrollBounceBehavior(.basedOnSize)
        // Keep the scroll view's bounds and insets stable as the map arrives.
        // Without a map, the page reserves the header's space itself.
        .ignoresSafeArea(edges: .top)
        // Like a navigation bar: no glass at rest over the map, glass as soon as Home scrolls.
        .scrollEdgeEffectHidden(isAtTop || dynamicTypeSize.isAccessibilitySize, for: .top)
        .safeAreaBar(edge: .top) {
            scrollingBar(couple, topInset: screen.topInset, atTop: isAtTop)
        }
        .homeMapCreditLine(isMapShown: creditsMap(couple), explorer: explorer)
    }

    /// The top and the cards, in the one scroll view.
    private func page(_ couple: HomeMapCouple?, _ screen: HomeMapScreen) -> some View {
        HomeMapPageLayout(fillHeight: reservesMapSpace ? screen.fillHeight : nil, reservesRows: leavesRoomForCards) {
            top(couple, screen)
                .onScrollVisibilityChange(threshold: 0.01) { visible in
                    if scrollingBarHeight != nil { scrollingBarHeight = topBarHeight }
                    mapIsVisible = visible
                }
            VStack(spacing: 0) {
                if !reservesMapSpace {
                    noMapNotice
                }
                sheet
                    // Padding, not `.contentMargins(for: .container)`, which here also added the
                    // margin under the tiles.
                    .padding(.horizontal, screen.sideMargin)
                    // A pinch or rotation on today's envelope moves the map behind it.
                    .environment(\.homeMapExplorer, couple == nil ? nil : explorer)
                    // Keep loading and loaded descendants in the same moving coordinate space.
                    .geometryGroup()
                    // The cards start just under the map's last full row, and the map fades on behind them.
                    .padding(.top, reservesMapSpace ? -HomeMapMetrics.cardsOverlap : PaeoniaSpacing.space24)
                    .onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(homeMapPageSpace)).minY } action: {
                        cardsTop = $0
                    }
            }
        }
        .coordinateSpace(.named(homeMapPageSpace))
        // ScrollView also asks for an ideal width. Keep that probe at the viewport width,
        // so the square tiles never start narrow and animate out of their first positions.
        .frame(width: screen.width)
    }

    // MARK: Top

    /// The map with both avatars on it, or the avatars in a row. The stories strip is the
    /// same view in both, in the same place. Everything on the map reads the map's height
    /// from the layout, in the same pass that sizes the cards.
    func top(_ couple: HomeMapCouple?, _ screen: HomeMapScreen) -> some View {
        ZStack(alignment: .top) {
            if couple != nil || showsMapPreview && !drawsAppleMap {
                mapBand(couple, screen)
            }

            storiesStrip(couple, screen)

            if let couple {
                heartLayer(couple, screen)
                    // Takes over from the row's heart in the same spot.
                    .transition(.identity)
                if !drawsAppleMap {
                    showBothButton(couple, screen)
                }
            }
        }
        .frame(
            // Reserve the width while empty, so the arriving map cannot expand from the center.
            maxWidth: .infinity,
            minHeight: reservesMapSpace ? screen.shortestBand(for: markerMeasurements) : nil,
            maxHeight: reservesMapSpace ? .infinity : nil,
            alignment: .top
        )
        // A pull down keeps the map against the top of the screen. Beside a column of cards,
        // the map doesn't scroll.
        .visualEffect { [pinned = reservesMapSpace && cardsColumnWidth == nil] content, proxy in
            content.offset(y: pinned ? min(0, -proxy.frame(in: .scrollView(axis: .vertical)).minY) : 0)
        }
    }

    /// The heart between the avatars when they sit together, and the hearts flying between them.
    private func heartLayer(_ couple: HomeMapCouple, _ screen: HomeMapScreen) -> some View {
        band(couple, screen) { metrics in
            let points = points(couple, metrics)
            let markers = drawsAppleMap ? appleMotion.frame?.markers : mapProjection?.markers
            // During a crossing the space for the heart closes before it
            // opens on the other side. Keep the portraits clear.
            let room = (points.separation - avatarSize) / HomeStoriesStrip.heartGap
            let heartOpacity = markers.map { $0.heart * min(1, max(0, room)) } ?? (couple.isNear ? 1 : rowHeartFade)
            if heartOpacity > 0, hearts != nil {
                let middle = CGPoint(x: (points.own.x + points.partner.x) / 2, y: (points.own.y + points.partner.y) / 2)
                // Together, the bar leaves the distance out and this heart says it, so VoiceOver
                // hears it here. A day-old place stops reading as together while the screen stays open.
                TimelineView(.everyMinute) { context in
                    togetherHeart
                        .accessibilityValue(couple.isTogether(at: context.date)
                            ? Text(.homeMapTogetherAccessibility) : Text(verbatim: ""))
                        .accessibilityIdentifier("home.map.heart")
                }
                .opacity(metrics.avatarOpacity(at: middle) * heartOpacity)
                .position(middle)
                .allowsHitTesting(couple.isNear)
            }
            KissLayer(start: points.own, end: points.partner, tapKisses: flights.kisses)
                .allowsHitTesting(false)
        }
    }

    /// Keep story controls available before location resolves, in the space reserved for the map.
    @ViewBuilder
    private func storiesStrip(_ couple: HomeMapCouple?, _ screen: HomeMapScreen) -> some View {
        if let stories, let storyPeople {
            HomeStoriesStrip(
                viewModel: stories,
                people: storyPeople,
                avatarSize: reservesMapSpace ? avatarSize : Self.rowAvatarSize,
                matchesMapRow: true,
                arrange: reservesMapSpace ? { own, partner in
                    AnyView(mapAvatars(own: own, partner: partner, couple: couple, screen: screen))
                } : nil,
                middle: !reservesMapSpace && hearts != nil && canSendHearts ? AnyView(rowHeart) : nil,
                partnerLocationCapturedAt: reservesMapSpace ? couple?.partner.capturedAt : nil,
                onMarkerMeasurements: { markerMeasurements = $0 }
            )
            // The row sits below the bar. The map, and the avatars on it, start at the top of
            // the screen, so the map stays put when it takes over from the row.
            .padding(.top, reservesMapSpace ? 0 : rowTop(screen))
            // Beside a column of cards, the row sits in the middle of the open map.
            .padding(.leading, reservesMapSpace ? 0 : screen.cardsColumnEnd ?? 0)
            // The row and the map put the avatars in the same spots when the map arrives, so
            // they swap at once instead of fading across, and fly on with the map.
            .animation(nil, value: reservesMapSpace)
        }
    }

    private func retainMapLocations() {
        guard case let .ready(current, partner, _) = mapState else {
            mapLocations = nil
            camera.projection = nil
            keepsAppleMap = false
            return
        }
        // Finish the intro on its original pair. Retargeting its origin halfway
        // through a turn would move the map and the portraits in one frame.
        if let projection = mapProjection, projection.introProgress > 0, projection.introProgress < 1 { return }
        let latest = HomeMapLocations(
            current: current.coordinate,
            partner: partner.coordinate
        )
        mapLocations = mapLocations?.retainingNearbyLocations(from: latest) ?? latest
    }
}

extension HomeMapLayout {
    /// The map, faded into the cards, with the open map above them sending hearts. Without
    /// the couple, the world faintly behind the row of avatars and the notice.
    private func mapBand(_ couple: HomeMapCouple?, _ screen: HomeMapScreen) -> some View {
        band(couple, screen) { metrics in
            map(couple, screen, metrics)
            // Always as tall as the map can get, so the map view never resizes while
            // the map grows or shrinks. Only the fade moves.
            .frame(width: screen.mapViewSize.width, height: screen.mapViewSize.height)
            .overlay(alignment: .top) { tabLight(screen) }
            .mask(alignment: .top) { mapMask(couple, metrics) }
            .padding(.leading, -screen.mapBleed.width)
            .padding(.trailing, -screen.mapTrailingBleed)
            .padding(.top, -screen.mapBleed.height)
            .opacity(mapOpacity(couple))

            if couple != nil {
                mapControls(metrics)
            }
        }
    }

    private func map(_ couple: HomeMapCouple?, _ screen: HomeMapScreen, _ metrics: HomeMapMetrics) -> some View {
        ZStack {
            if !drawsAppleMap || mapTiles.showsMapHeader {
                liveMap(couple, screen, metrics)
            }
            if drawsAppleMap, let couple {
                backupMap(couple, screen, metrics)
                    .transition(.opacity)
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: drawsAppleMap)
    }

    private func backupMap(_ couple: HomeMapCouple, _ screen: HomeMapScreen, _ metrics: HomeMapMetrics) -> some View {
        let markers = HomeMapMarkers(points: landingPoints(couple, metrics), heart: couple.isNear ? 1 : 0)
        let target = HomeMapFrame(framing(couple, metrics), markers: markers)
        let key = HomeMapLibreView.FramingKey(
            current: couple.currentCoordinate, partner: couple.partnerCoordinate, box: metrics.framedBox,
            size: screen.mapViewSize, avatarSize: avatarSize, landing: markers.points
        )
        return HomeAppleMap(
            camera: .init(appleMotion.frame ?? target, viewSize: screen.mapViewSize, area: screen.openMapInMapView),
            margins: screen.openMapMargins
        )
        .onChange(of: key, initial: true) { previous, current in
            let row = previewedMap ? waitingPoints(metrics) : nil
            appleMotion.show(
                target, from: row, changesLocation: !current.hasSameLocations(as: previous),
                animated: !reduceMotion && current.size == previous.size
            )
            // Returning from a tab or cover must not replay the row's entrance.
            previewedMap = false
        }
        .onAppear {
            keepsAppleMap = true
            camera.projection = nil
            explorer.detach()
        }
        .onDisappear { appleMotion.stop() }
    }

    private func liveMap(_ couple: HomeMapCouple?, _ screen: HomeMapScreen, _ metrics: HomeMapMetrics) -> some View {
        HomeMapLibreView(
            places: couple.map { places($0, metrics) },
            avatarSize: avatarSize,
            compass: compass,
            introSpots: couple.flatMap { introSpots($0, metrics) },
            // Home also mounts under the App Store's purchase sheet after a purchase.
            // The intro waits until nothing covers the app, so the person sees it.
            canStartIntro: launchContentRevealed && scenePhase == .active,
            launchFlight: launchMapFlight,
            explorer: explorer,
            tiles: mapTiles,
            pinnedMarkers: { points, zoom, direction in
                pinnedMarkers(points, zoom: zoom, direction: direction, couple: couple, metrics: metrics)
            },
            onLoaded: { keepsAppleMap = false },
            onProjection: { [camera] projection in
                let projection = projection.offsetBy(screen.pageOffset)
                guard camera.projection != projection else { return }
                let landed = camera.projection?.introProgress != 1 && projection.introProgress == 1
                camera.projection = projection
                if landed {
                    previewedMap = false
                    retainMapLocations()
                }
            }
        )
        // The view lists nothing itself (`FramingMapView`), so SwiftUI's element for it would
        // be an empty, unnamed box the size of the map.
        .accessibilityHidden(true)
    }

    private func mapControls(_ metrics: HomeMapMetrics) -> some View {
        Group {
            // The faded map under the cards does nothing on a tap, but SwiftUI hands the
            // page's map gesture only touches that land on something. The areas over the map
            // decide whether a drag or a pinch from here moves it. Apple Maps can't be moved,
            // and this would cover its Legal link.
            if !drawsAppleMap {
                Color.clear
                    .contentShape(Rectangle())
                    .accessibilityHidden(true)
            }

            // A tap on the open map sends a heart, as on the map card. Only down to the
            // cards, so a tap between two cards does nothing, and above Apple Maps' logo
            // and Legal link.
            Color.clear
                .frame(height: metrics.framedBottom - (drawsAppleMap ? HomeAppleMap.attributionHeight : 0))
                .contentShape(Rectangle())
                .onTapGesture { sendHeart() }
                .homeMapArea("map", explorer)
                // VoiceOver sends hearts from the distance line in the bar.
                .accessibilityHidden(true)
                // A drag on the column of cards scrolls them.
                .padding(.leading, metrics.screen.cardsColumnEnd ?? 0)
        }
    }

    /// Align the row with the top of the map's marker area. The bar includes
    /// extra padding for its glass. Counting that here would make the first
    /// map frame push the portraits up on a short map.
    func rowTop(_ screen: HomeMapScreen) -> CGFloat {
        screen.barBottom + (screen.cardsColumnEnd == nil ? PaeoniaSpacing.space8 : PaeoniaSpacing.space24)
    }

    /// Every way of sending a heart (the row's heart, a tap on the map, the VoiceOver action)
    /// gives the same feedback.
    func sendHeart() {
        guard let hearts else { return }
        flights.send()
        hearts.tap()
    }

    var mapProjection: HomeMapProjection? { camera.projection }

    var reservesMapSpace: Bool { mapState == .loading || couple != nil }

    /// Apple Maps fills the screen beside the column of cards while OpenFreeMap can't draw.
    /// Nothing lies under the open map there, so Apple's logo and Legal link can sit on it.
    var drawsAppleMap: Bool { cardsColumnWidth != nil && (keepsAppleMap || !mapTiles.showsMapHeader) }

    /// Without both places, the world shows faintly behind the avatars as a hint of the map.
    /// Not once the relationship has ended, since no map will come.
    var showsMapPreview: Bool {
        !reservesMapSpace && mapState != .partnerUnknown(.relationshipEnded)
    }

    /// The heart between the avatars in the row, with the hearts flying from one to the other.
    private var rowHeart: some View {
        let reach = (Self.rowAvatarSize + HomeStoriesStrip.heartGap) / 2
        return togetherHeart
            .overlay {
                KissLayer(
                    start: CGPoint(x: Self.rowAvatarSize / 2, y: Self.rowAvatarSize / 2),
                    end: CGPoint(x: Self.rowAvatarSize / 2 + 2 * reach, y: Self.rowAvatarSize / 2),
                    tapKisses: flights.kisses
                )
                .frame(width: Self.rowAvatarSize + 2 * reach, height: Self.rowAvatarSize)
                .allowsHitTesting(false)
            }
    }

    /// Side by side, the glossy heart sits in the gap between the two avatars and sends hearts.
    private var togetherHeart: some View {
        Button(action: sendHeart) {
            GlossyHeart(width: HomeStoriesStrip.heartWidth, tapCount: flights.sentCount)
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.heartsSendAction))
        .accessibilityHint(Text(.heartsSendHint(partnerName)))
    }

    static var rowAvatarSize: CGFloat { 72 }

    // MARK: No map

    /// Why there is no map and what to do about it, with a line between it and the cards.
    @ViewBuilder
    var noMapNotice: some View {
        if let notice = HomeMapNotice(
            state: mapState, partnerName: partnerName, onPromptCurrentLocation: onPromptCurrentLocation
        ), notice.id != dismissedNotice {
            HomeMapNoticeView(notice: notice) {
                withAnimation(reduceMotion ? nil : PaeoniaMotion.homeLayoutChange) {
                    dismissedNotice = notice.id
                }
            }
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.top, PaeoniaSpacing.space24)
            .transition(.opacity)

            Rectangle()
                .fill(Color.paeoniaTextPrimary.paeoniaShade(.subtle))
                .frame(height: 1)
                .contentMargins(for: .container, edges: .horizontal)
                .padding(.top, PaeoniaSpacing.space24)
                .accessibilityHidden(true)
        }
    }

    /// Not while the map is still loading, and nobody receives hearts once the
    /// relationship has ended.
    var canSendHearts: Bool {
        switch mapState {
        case .loading, .partnerUnknown(.relationshipEnded): false
        default: true
        }
    }
}

/// The page's own coordinates, which start at the top of the screen.
private nonisolated let homeMapPageSpace = "HomeMapLayout.page"
