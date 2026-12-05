import SwiftUI

/// The full call screen. The partner's face and name on both partners' petal colors, what the call is doing, their
/// local time, and the controls. During video one of up to three videos fills the screen, the partner's camera, their
/// shared screen or your own, and the others are previews in a corner you drag them to (`CallStageView`). A tap on a
/// preview makes it the big one. A swipe down, or the chevron, shrinks the call to the bubble, or to the ring pill
/// while the partner's call rings inside the app. Open Just us, in the ••• menu at the top right, shrinks the call to
/// its bubble and slides "Just us" in over the app, as a tap on the partner's message notice does. Together, in the row
/// at the bottom, opens a menu of things to do together (`callTogetherMenu`). What the partner just did and the call's
/// own news show above the controls (`CallNotices`), because the partner's avatar and the app's banners are under the
/// call. Where the partner is shows in the line with the call's time under the name (`CallTitlePlace`), and while a
/// video call's controls hide, as a pill on the bottom edge (`CallPlacePill`). During video the controls fade out
/// after a few seconds without a touch, so nothing covers the video, and a tap brings them back. A tap hides them at
/// once too, and a second brings them back, except on the person's own back camera, where it focuses. What stays
/// while the rest hides, the photo button, the zoom slider, the previews and the pill, falls to the corners and the
/// bottom edge. One model lays out everything
/// over the videos, shown or hidden, and the previews rest clear of it (`CallOverlayChrome`). The previews tuck away
/// at the side they are pushed over, and their tab brings them back.
/// While the person's own camera fills the screen alone, the controls never hide, because a tap there focuses.
/// The partner's shared screen is the other exception to the wait. While it is the
/// big video the controls stay until a tap, which hides them and the person's own preview and lets the screen fill the
/// display, with the partner's camera still in the corner (`CallSharedScreenMode`). Over any video, the
/// person's own camera has a row above the call's buttons, with the flip button at its end and, with the back camera on,
/// the flashlight and a zoom slider (`CallCameraControls`). A
/// pinch on the person's own camera zooms too. A double-tap on the video flips the person's camera, so a tap that
/// shows or hides the controls waits for a second one (`CallDoubleTap`). A phone held on its side turns the
/// videos and the symbols the way it is held, while the screen stays upright (`CallTurn`), and the top bar moves to the
/// edge that is the top to the person (`CallTurnedHUD`). Each photo of the call flashes the screen white and taps the
/// phone, like a camera's shutter. In sleep mode the dark sleep screen covers all of it while the call is under
/// way (`CallSleepScreen`).
struct CallScreen: View {
    let center: CallCenter
    let session: CallSession
    let participants: DailyChallengeParticipants
    var callout: PresenceCallout?
    /// What the partner opened from Together, which stays until it is opened or closed.
    var together: CallTogetherNotice?
    /// Shrinks the call to its bubble and opens what the callout is about.
    var openCallout: (PresenceDestination) -> Void = { _ in }
    var openTogether: (CallTogetherNotice) -> Void = { _ in }
    var dismissTogether: () -> Void = {}
    /// The pill that says where the partner is (`PartnerPresenceModel.callPill`).
    var placePill: PresencePlacePill.Content?
    /// Shrinks the call to its bubble and opens where the partner is.
    var openPlace: (AppPlace) -> Void = { _ in }
    /// Shrinks the call to its bubble, or to the ring pill while the partner's call rings in the app.
    var minimize: () -> Void = {}
    /// Which video fills the screen and how the previews follow it.
    @Binding var stageOrder: CallStageOrder
    /// Where the person dragged the previews to, or nil until they have.
    @Binding var thrownCorner: CallPreviewCorner?
    /// "Just us" can open, which needs a couple.
    var canOpenChat = false
    /// How the phone is held. It turns the videos only while one shows.
    var deviceTurn = CallTurn.none
    /// The turn button, while Portrait Orientation Lock keeps the call upright on a phone held
    /// another way, or just after a tap on it (`CallHoldSensor.choice`).
    var turnChoice: CallTurnChoice?
    var toggleTurn: () -> Void = {}
    /// The no-answer screen's recorder and the partner's reply. Nil where a call cannot send.
    var followUp: CallFollowUpModel?
    /// Closes the no-answer screen and calls again.
    var callAgain: () -> Void = {}
    /// Declines the partner's ringing call and sends them this message. Nil without a couple.
    var declineWithReply: ((String) -> Void)?
    /// The person writes their own message to decline with, or stopped writing.
    var setWritingReply: (Bool) -> Void = { _ in }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.openURL) private var openURL
    @Environment(\.callScreenPins.turnChoice) private var pinnedTurnChoice
    @AccessibilityPresentation(.controls) private var systemShowsControls
    @Environment(\.callScreenPins.hud) private var pinnedHUD
    @Environment(\.callScreenPins.place) private var pinnedPlace
    @Environment(\.callScreenPins.previewsTucked) private var pinnedTuck
    @State private var dragOffset: CGFloat = 0
    /// A swipe down is under way. It resets when the system cancels the swipe too, such as for Notification Center,
    /// which never calls `onEnded`, so the screen still goes back up (`swipeDownStopped`).
    @GestureState private var isSwipingDown = false
    @State private var swipeDownEnded = false
    /// The height of what sits under the face while the call runs. An ended call keeps it, so the
    /// face and the name stay put when the call ends.
    @State private var bottomHeight: CGFloat?
    /// What the overlay's model lays out, as each is drawn at its own size (`CallOverlayChrome.Input`).
    @State private var measured = Measured()
    @State private var previewsTucked = false
    @State private var isHUDHidden = false
    /// Counts taps on the controls, so each one starts the wait before they hide again.
    @State private var hudTouches = 0
    @State private var isAdjustingZoom = false
    /// Two fingers pinch the person's own camera. The swipe down can't see the second finger, so it
    /// is off meanwhile.
    @State private var isPinching = false
    /// A tap's toggle of the controls, waiting out a double-tap's second tap.
    @State private var pendingToggle: Task<Void, Never>?
    /// When a double-tap last flipped the camera. Its second tap also reaches the camera's own single tap, in either
    /// order, and must not toggle the controls after the flip.
    @State private var lastFlip: ContinuousClock.Instant?
    @State private var isTogetherShown = false
    @State private var isMoreOpen = false
    /// Measured here, because the stage ignores the safe area and reads none of its own.
    @State private var safeArea = EdgeInsets()
    /// The screen's size in points, which sizes a photo's canvas.
    @State private var screenSize = CGSize.zero
    /// The turn the videos and symbols show, which follows `wantedTurn`.
    @State private var turn = CallTurn.none
    /// Under Reduce Motion the videos fade out and back in instead of moving (`changeStage`).
    @State private var stageOpacity: Double = 1
    /// The box for a message of the person's own to decline with is up.
    @State private var isWritingReply = false

    /// Between the controls and the bottom of the safe area.
    nonisolated static let bottomPadding = PaeoniaSpacing.space24

    private var isEnded: Bool {
        if case .ended = session.phase { return true }
        return false
    }

    private var isUnderWay: Bool {
        session.phase.isUnderWay
    }

    private var stage: CallStage {
        stageOrder.stage(for: session)
    }

    private var cornerBinding: Binding<CallPreviewCorner> {
        Binding(get: { previewCorner }, set: { thrownCorner = $0 })
    }

    /// Where the previews sit: where the person threw them, or the corner a phone held this way starts them in.
    private var previewCorner: CallPreviewCorner {
        thrownCorner ?? .starting(turn: turn)
    }

    /// What the shutter takes: the stage as the person arranged it, in the shape the way they hold the phone gives.
    private var photoLayout: CallPhotoLayout? {
        CallPhotoLayout(
            stage: stage, session: session, corner: previewCorner, turn: turn, screen: screenSize)
    }

    /// Over a camera under Reduce Motion the previews and the pill stay put while the controls fade. Over a
    /// shared screen the stage fades instead (`changeStage`), so the partner's camera moves into the corner
    /// the controls leave. Otherwise, when the controls hide, what stays falls to the corners and the bottom
    /// edge.
    private var makesRoomForControls: Bool {
        showsHUD || (reduceMotion && !isPartnerScreenMain)
    }

    /// The camera group stays while the controls hide only while the person's own camera is big. Over a preview
    /// it would push the pill up over the partner's face.
    private var keepsCameraGroup: Bool {
        hasCameraRow && center.backCamera?.zoom != nil && stage.fills(.local)
    }

    /// The whole display: `screenSize` leaves out the safe area.
    private var displaySize: CGSize {
        CGSize(
            width: screenSize.width + safeArea.leading + safeArea.trailing,
            height: screenSize.height + safeArea.top + safeArea.bottom)
    }

    /// Everything over the videos, laid out once, for the stage, the top bar and the layer of what floats.
    private var chrome: CallOverlayChrome {
        let previews = stage.previews.map { $0.previewSize(in: session, sideways: turn.isSideways) }
        let column = CGSize(
            width: previews.map(\.width).max() ?? 0,
            height: previews.map(\.height).reduce(0, +)
                + CallStageLayout.previewGap * CGFloat(max(0, previews.count - 1)))
        let seen = turn.asSeen(displaySize)
        return CallOverlayChrome(.init(
            display: displaySize, safeArea: safeArea, turn: turn, turnedBar: isTurnedHUD,
            fallen: !makesRoomForControls, title: measured.title, topButtons: isUnderWay ? measured.topButtons : .zero,
            callButtons: isEnded ? .zero : measured.callButtons,
            cameraRow: hasCameraRow && !isEnded
                ? .init(torch: center.backCamera?.isTorchOn != nil, zoom: center.backCamera?.zoom != nil) : nil,
            micWaiting: session.isWaitingForMicrophone && !isEnded ? measured.micWaiting : nil,
            photo: hasPhotoButton, keepsCameraGroup: keepsCameraGroup, turnButton: shownTurnChoice != nil,
            sharedScreenTurnButton: sharedScreenTurnChoice != nil,
            pill: hudPlacePill == nil ? nil : CGSize(
                width: measured.pill.width, height: max(0, measured.pill.height - 2 * PresencePlacePill.tapMargin)),
            notices: showsNotices ? measured.notices : [],
            seam: CallStageLayout.seam(stage, session: session, seen: seen, held: turn),
            tuck: previewsTucked && !previews.isEmpty
                ? CallOverlayChrome.Tuck(corner: previewCorner, column: column) : nil,
            sharedScreen: .init(stage: stage, session: session, mode: sharedScreen)))
    }

    /// The sizes `chrome` takes from the views it places.
    private struct Measured: Equatable {
        var title = CGSize.zero
        var topButtons = CGSize.zero
        var callButtons = CGSize.zero
        var micWaiting = CGSize.zero
        var pill = CGSize.zero
        var notices: [CGSize] = []
    }

    /// How far the name's block keeps from the top bar or the controls while no video fills the screen: 16 pt
    /// clear of the previews at that edge of the screen, so the block moves aside as the partner's tile does in
    /// FaceTime with their camera off.
    private func identityClearance(from edge: VerticalEdge, chrome: CallOverlayChrome) -> CGFloat {
        let least = PaeoniaSpacing.space24
        guard !hasMainVideo, !previewsTucked, !stage.previews.isEmpty,
              let previews = CallStageLayout(
                  stage: stage, session: session, in: CGRect(origin: .zero, size: displaySize), chrome: chrome,
                  corner: previewCorner, turn: turn, sharedScreen: sharedScreen
              ).previews
        else { return least }
        let isTop = previews.midY < displaySize.height / 2
        switch edge {
        case .top where isTop:
            let bar = safeArea.top + PaeoniaSpacing.space8 + PaeoniaSpacing.compactButtonHeight
            return max(least, previews.maxY + CallOverlayChrome.clearance - bar)
        case .bottom where !isTop:
            let stack = displaySize.height - safeArea.bottom - Self.bottomPadding - (bottomHeight ?? 0)
            return max(least, stack - previews.minY + CallOverlayChrome.clearance)
        default:
            return least
        }
    }

    /// The person's own camera sends, so the row of its controls shows over every video, hidden or not.
    private var hasCameraRow: Bool {
        stage.sources.contains(.local)
    }

    private var hasPhotoButton: Bool {
        isUnderWay && photoLayout != nil
    }

    /// A phone on its side lays the top bar along the edge that is the top to the person (`CallTurnedHUD`).
    private var isTurnedHUD: Bool {
        hasMainVideo && turn.isSideways
    }

    /// Where the partner is, or where a scenario pins them for a screenshot.
    private var shownPlace: PresencePlacePill.Content? {
        pinnedPlace ?? placePill
    }

    private var hasMainVideo: Bool {
        stage.main != nil
    }

    private var isPartnerScreenMain: Bool {
        stage.main == .partnerScreen
    }

    /// The turn the videos should take: none without video.
    private var wantedTurn: CallTurn {
        stage.sources.isEmpty ? .none : deviceTurn
    }

    var body: some View {
        let chrome = chrome
        // The taps only hide and show the controls, except on the person's own big camera, where a tap
        // focuses and the controls stay (`canToggleHUD`). VoiceOver and Switch Control reach the same
        // toggle on the big shared screen, the only place where they hide the controls.
        ZStack {
            // A video covers it, so it stops drifting meanwhile.
            CallScreenBackground(isMoving: !hasMainVideo)
                .gesture(swipeDown, including: swipeMask)
            CallScreenStage(
                engine: center.engine, session: session, order: stageOrder, partnerName: participants.partnerName,
                partnerPhoto: participants.partnerProfilePhotoAssetID, chrome: chrome, turn: turn,
                corner: cornerBinding, isTucked: $previewsTucked, sharedScreen: sharedScreen,
                toggleSharedScreen: isPartnerScreenMain && canToggleHUD ? { toggleHUD() } : nil,
                bringForward: bringForward, zoom: center.backCamera?.zoom, onPinch: pinchChanged,
                onCameraTap: cameraTapped(focused:), onCameraDoubleTap: doubleTapped, touched: { hudTouches += 1 },
                fade: { changeStage(PaeoniaMotion.stateChange, $0) })
            .opacity(stageOpacity)
            .gesture(swipeDown, including: swipeMask)
            // A fitted shared screen leaves the bars nothing to darken.
            if hasMainVideo, !isPartnerScreenMain {
                scrims.callHUD(isShown: showsHUD)
            }
            if hasMainVideo {
                CallHeartPulse(count: session.heartPulses, size: 120)
                    .environment(\.callTurn, turn)
            }
            CallPhotoFlash(count: session.photoFlashes)
            hud(chrome)
                .environment(\.callTurn, turn)
            if isTurnedHUD {
                turnedHUD(chrome)
            }
            floating(chrome)
            if session.offersFollowUp, let followUp, followUp.isVideoOpen, let video = followUp.video {
                CallVideoMessageRecorder(model: video, send: followUp.sendVideo, close: followUp.closeVideo)
                    .transition(.opacity)
            }
        }
        // Every control draws a plain dark fill, never Liquid Glass (`PaeoniaGlassMode`): over live video glass
        // redraws from the video's pixels every frame, and it morphed oddly as the controls hid.
        .environment(\.paeoniaGlassMode, .plain)
        // Buttons and the callout win their own taps. While the controls are hidden they take
        // none, so the first tap only brings them back.
        .onGeometryChange(for: EdgeInsets.self, of: { $0.safeAreaInsets }, action: { safeArea = $0 })
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { screenSize = $0 })
        .contentShape(.rect)
        // Hides with the controls, as in full-screen video, so the photo button's corner is clear.
        .statusBarHidden(!makesRoomForControls)
        .gesture(
            TapGesture(count: 2).onEnded { doubleTapped() }
                .exclusively(before: TapGesture().onEnded { screenTapped() }),
            isEnabled: canDoubleTapFlip
        )
        .gesture(TapGesture().onEnded { screenTapped() }, isEnabled: !canDoubleTapFlip)
        .callSleepScreen(
            session: session, engine: center.engine, partnerName: participants.partnerName,
            partnerTimeZone: center.partnerTimeZone, minimize: shrink)
        .offset(y: dragOffset)
        .onChange(of: isSwipingDown) { _, isSwiping in
            if !isSwiping { swipeDownStopped() }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: session)
        .animation(reduceMotion ? nil : PaeoniaMotion.callOverlay, value: shownCallout)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: shownPlace)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: center.backCamera != nil)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: followUp?.isVideoOpen)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: shownTurnChoice)
        .task(id: session.id) { center.engine.refreshCallContext() }
        .task(id: HUDTimer(
            canToggle: canToggleHUD, hidesWhenIdle: hidesHUDWhenIdle, isHidden: isHUDHidden, touches: hudTouches
        )) {
            await hideHUDWhenIdle()
        }
        // Otherwise a share that starts while the controls are hidden opens full, and the partner's
        // face is gone without a tap.
        .onChange(of: isPartnerScreenMain) { _, isScreen in
            guard isScreen else { return }
            withAnimation(reduceMotion ? nil : Self.hudFade) { isHUDHidden = false }
        }
        // Over the person's own big camera every tap focuses, so hidden controls would have no way back.
        .onChange(of: stage.main == .local) { _, isOwn in
            guard isOwn else { return }
            withAnimation(reduceMotion ? nil : Self.hudFade) { isHUDHidden = false }
        }
        .onChange(of: wantedTurn, initial: true) { _, wanted in follow(wanted) }
        .onAppear {
            isHUDHidden = pinnedHUD == .hidden
            if let pinnedTuck {
                thrownCorner = CallPreviewCorner(vertical: previewCorner.vertical, horizontal: pinnedTuck)
                previewsTucked = true
            }
        }
        // agent-device lists accessibility-hidden controls too, so a script reads the state here (`CallHUDPin`).
        .overlay(alignment: .topLeading) {
            if pinnedHUD != nil {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityIdentifier("calls.hud")
                    .accessibilityLabel(Text(verbatim: showsHUD ? "shown" : "hidden"))
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityIdentifier("calls.chrome")
                    .accessibilityLabel(Text(verbatim: chrome.marker))
            }
        }
        .callTogetherMenu(isShown: $isTogetherShown, engine: center.engine, isUnderWay: isUnderWay, turn: turn,
                           partnerName: participants.partnerName, open: openCallout)
        .accessibilityAction(.escape) { shrink() }
        .modifier(CallReplyWriter(
            isPresented: $isWritingReply, partnerName: participants.partnerName,
            send: { declineWithReply?($0) }, setWriting: setWritingReply))
    }

    // MARK: - Layout

    /// Only while a video shows, because only videos turn.
    private var shownTurnChoice: CallTurnChoice? {
        stage.sources.isEmpty || isEnded ? nil : pinnedTurnChoice ?? turnChoice
    }

    /// The shared screen's turn button, while the partner's screen is on the stage and lies on its side. It turns
    /// with the call, so its symbol stands upright to the person.
    private var sharedScreenTurnChoice: CallTurnChoice? {
        guard !isEnded, stage.sources.contains(.partnerScreen), let choice = session.partnerScreenTurn.choice else {
            return nil
        }
        return CallTurnChoice(turn: .none, turnsBack: choice.turnsBack)
    }

    private var showsNotices: Bool {
        CallNotices.showsAny(session, callout: shownCallout, together: together)
    }

    /// Dark edges over the big video, so the name and the buttons stay readable.
    private var scrims: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.black.opacity(CallScrim.top), .clear], startPoint: .top, endPoint: .bottom)
                .frame(height: CallScrim.topHeight)
            Spacer(minLength: 0)
            LinearGradient(colors: [.clear, .black.opacity(CallScrim.bottom)], startPoint: .top, endPoint: .bottom)
                .frame(height: CallScrim.bottomHeight)
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }

    private func hud(_ chrome: CallOverlayChrome) -> some View {
        VStack(spacing: 0) {
            if !isTurnedHUD { topBar(chrome) }
            if hasMainVideo {
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: identityClearance(from: .top, chrome: chrome))
                // Everything in it is read, so on a turned phone it turns as one block, as the symbols do.
                CallTurnedBlock(turn: turn) {
                    CallIdentity(
                        engine: center.engine,
                        session: session,
                        participants: participants,
                        partnerTimeZone: center.partnerTimeZone,
                        placePill: isEnded ? nil : shownPlace,
                        openPlace: openPlace
                    )
                        .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
                        .rotationEffect(turn.angle)
                }
                Spacer(minLength: identityClearance(from: .bottom, chrome: chrome))
            }
            bottom(chrome)
                .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
        }
        // The top bar spans the screen, so on an iPad it lines up with the previews in its corners.
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .padding(.bottom, Self.bottomPadding)
    }

    private func turnedHUD(_ chrome: CallOverlayChrome) -> some View {
        CallTurnedHUD(turn: turn, bar: chrome.turnedBar ?? .zero, showsHUD: showsHUD, hasScrim: !isPartnerScreenMain) {
            HStack(alignment: .callTitleMiddle, spacing: PaeoniaSpacing.space12) {
                minimizeButton
                videoTitle
            }
            .callHUD(isShown: showsHUD)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { measured.title = $0 }
        } buttons: {
            topBarButtons(chrome)
        }
    }

    /// Pointing at the charging port, because the call shrinks down the screen there, so on a turned phone it
    /// turns back against the top bar it sits in. The no-answer screen has no call left to shrink, so there it
    /// closes the screen, and it waits, dimmed, while a message is recorded or sent (`CallOverlayModel.minimize`).
    private var minimizeButton: some View {
        Button(action: shrink) {
            Image(systemName: "chevron.down")
                .font(.system(size: 17, weight: .semibold))
                .rotationEffect(isTurnedHUD ? -turn.angle : .zero)
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
        .disabled(session.offersFollowUp && followUp?.isBusy == true)
        .accessibilityLabel(Text(session.offersFollowUp ? .callsNoAnswerClose : .callsMinimize))
        .accessibilityIdentifier("calls.minimize")
    }

    private func topBar(_ chrome: CallOverlayChrome) -> some View {
        HStack(alignment: .top, spacing: PaeoniaSpacing.space12) {
            HStack(alignment: .top, spacing: PaeoniaSpacing.space12) {
                minimizeButton

                if hasMainVideo, !turn.isSideways {
                    videoTitle
                }
            }
            .callHUD(isShown: showsHUD)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { measured.title = $0 }
            Spacer(minLength: 0)
            topBarButtons(chrome)
        }
        // Without it the chevron's accessibility frame spans the whole row once the buttons sit in it,
        // so VoiceOver outlines the row and a tap at the frame's middle misses.
        .accessibilityElement(children: .contain)
        .padding(.top, PaeoniaSpacing.space8)
    }

    /// The photo button falls from the bar to its piece while the controls hide.
    @ViewBuilder
    private func topBarButtons(_ chrome: CallOverlayChrome) -> some View {
        if isUnderWay {
            CallTopBarButtons(
                session: session, engine: center.engine, partnerName: participants.partnerName,
                photo: photoLayout, openTogether: { isTogetherShown = true }, showsMenu: showsHUD,
                captureOffset: chrome.shift(.photo, drawnTurned: isTurnedHUD), setMenuOpen: { isMoreOpen = $0 },
                touched: { hudTouches += 1 })
                .onGeometryChange(for: CGSize.self) { $0.size } action: { measured.topButtons = $0 }
                .transition(.opacity)
        }
    }

    /// The group that stays slides from the row to its piece on the bottom edge, upright or turned.
    private func cameraRow(_ chrome: CallOverlayChrome) -> some View {
        CallCameraControls(
            center: center, session: session, showsButtons: showsHUD, keepsGroup: keepsCameraGroup,
            onZoomEditingChanged: { isAdjustingZoom = $0 }, touched: { hudTouches += 1 })
            .offset(chrome.shift(.camera(.flip)))
            .transition(.opacity)
    }

    @ViewBuilder
    private func bottom(_ chrome: CallOverlayChrome) -> some View {
        if isEnded {
            // In a stack, because a frame on the empty view an ordinary ending shows takes no space.
            VStack(spacing: 0) { endedActions }
                .frame(maxWidth: .infinity, minHeight: bottomHeight ?? CallControlButton.size + PaeoniaSpacing.space32)
        } else {
            VStack(spacing: 0) {
                if session.isWaitingForMicrophone {
                    Text(.callsMicrophoneWaiting(participants.partnerName))
                        .font(PaeoniaTypography.body)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { measured.micWaiting = $0 }
                        .padding(.bottom, PaeoniaSpacing.space16)
                        .transition(.opacity)
                }
                VStack(spacing: PaeoniaSpacing.space16) {
                    if hasCameraRow {
                        cameraRow(chrome)
                    }
                    controls
                        .simultaneousGesture(TapGesture().onEnded { hudTouches += 1 })
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { measured.callButtons = $0 }
                        .callHUD(isShown: showsHUD)
                }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomHeight = $0 }
        }
    }

    private var shownCallout: PresenceCallout? {
        isEnded ? nil : callout
    }

    /// The pill on the bottom edge of a video call while the controls hide. While they show, the place is in
    /// the top bar's status line (`CallTitlePlace`), in every layout.
    private var hudPlacePill: PresencePlacePill.Content? {
        hasMainVideo && !showsHUD ? shownPlace : nil
    }

    /// Answering swaps Answer and Decline for the call controls in one place, one fading out
    /// before the other fades in, so the two rows never show on top of each other.
    private var controls: some View {
        ZStack {
            if session.direction == .incoming, session.phase == .ringing {
                CallAnswerControls(
                    engine: center.engine, declineWithReply: declineWithReply,
                    writeReply: { isWritingReply = true })
                    .transition(Self.controlsSwap)
            } else {
                CallControls(
                    session: session, engine: center.engine,
                    openChat: canOpenChat ? { openCallout(.place(.chat(.couple))) } : nil)
                    // The Together menu's cards sit over this row, so it fades out under them.
                    .opacity(isTogetherShown ? 0 : 1)
                    .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isTogetherShown)
                    .transition(Self.controlsSwap)
            }
        }
    }

    private static let controlsSwap = AnyTransition.asymmetric(
        insertion: .opacity.animation(PaeoniaMotion.easeOut(duration: 0.2).delay(0.12)),
        removal: .opacity.animation(PaeoniaMotion.easeOut(duration: 0.12))
    )

    /// What the person can do about a call that could not go through. Waiting does not help with
    /// the microphone, so that one opens Settings. A call that could not connect or dropped calls
    /// again, and so does a call back to an old name, by the partner's name now.
    @ViewBuilder
    private var endedActions: some View {
        switch session.phase {
        case .ended(.failed(.microphoneDenied)):
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            } label: {
                Text(.commonOpenSettings)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
        case .ended(.failed(.other)):
            PaeoniaSupportLink()
        case .ended(.failed(.couldNotConnect)), .ended(.failed(.oldName)):
            CallControlButton(
                systemImage: "phone.fill", title: .callsFailedCallAgain, fill: .paeoniaSuccess,
                identifier: "calls.failed.callAgain", action: callAgain)
        case .ended(.noAnswer), .ended(.couldNotRing), .ended(.partnerCouldNotAnswer):
            if session.offersFollowUp, let followUp {
                CallNoAnswerActions(model: followUp, partnerName: participants.partnerName, callAgain: callAgain)
            }
        default:
            EmptyView()
        }
    }
}

// MARK: - Over the video

extension CallScreen {
    /// The partner's name and what the call is doing, over the video.
    private var videoTitle: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            HStack(spacing: PaeoniaSpacing.space4) {
                Text(verbatim: participants.partnerName)
                    .font(PaeoniaTypography.sectionTitle)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .lineLimit(1)
                if session.isPartnerMuted {
                    CallPartnerMutedSymbol(partnerName: participants.partnerName)
                }
            }
            .alignmentGuide(.callTitleMiddle) { $0[.bottom] + PaeoniaSpacing.space2 / 2 }
            // Between the chevron and the bar's buttons a long status, such as "Reconnecting…", and a place don't fit
            // on one line, so the place goes under the status rather than wrap it and cut itself short.
            ViewThatFits(in: .horizontal) {
                HStack(spacing: PaeoniaSpacing.space8) { videoStatus }
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) { videoStatus }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("calls.title")
        .transition(.opacity)
    }

    @ViewBuilder
    private var videoStatus: some View {
        CallStatusLine(
            phase: session.phase, direction: session.direction, isVideo: session.isVideo,
            font: PaeoniaTypography.caption)
        if showsHUD, let place = shownPlace {
            CallTitlePlace(content: place, open: openPlace)
                .transition(.opacity)
        }
    }

    /// What floats over the videos at its piece (`CallOverlayChrome`): the rotate buttons, the pill, the notices and
    /// the tab of tucked previews.
    private func floating(_ chrome: CallOverlayChrome) -> some View {
        GeometryReader { _ in
            if let choice = shownTurnChoice, let rect = chrome.rect(.turnButton) {
                CallTurnButton(choice: choice) {
                    toggleTurn()
                    hudTouches += 1
                }
                    .modifier(CallChromePlacement(rect: rect, turn: turn, display: displaySize, turns: false))
            }
            if let choice = sharedScreenTurnChoice, let rect = chrome.rect(.sharedScreenTurnButton) {
                CallTurnButton(choice: choice, sharedScreenOf: participants.partnerName) {
                    center.engine.turnSharedScreen()
                    hudTouches += 1
                }
                .modifier(CallChromePlacement(rect: rect, turn: turn, display: displaySize))
            }
            if let pill = hudPlacePill, let rect = chrome.rect(.pill) {
                CallPlacePill(content: pill, open: openPlace)
                    .fixedSize()
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { measured.pill = $0 }
                    .modifier(CallChromePlacement(
                        rect: rect.insetBy(dx: 0, dy: -PresencePlacePill.tapMargin), turn: turn, display: displaySize))
                    .transition(.opacity)
            }
            notices(chrome)
            if let rect = chrome.rect(.previewTab) {
                previewTab(at: rect)
            }
        }
        .ignoresSafeArea()
    }

    /// The notices, each at its piece, laid out in a width that never depends on where they go.
    private func notices(_ chrome: CallOverlayChrome) -> some View {
        // The display measures zero before its first layout.
        let width = max(
            min(turn.asSeen(displaySize).width - 2 * CallHiddenCorners.edge, PaeoniaSpacing.focusedContentWidth), 0)
        let rects = chrome.pieces.filter { if case .notice = $0.part { true } else { false } }.map(\.rect)
        let block = rects.first.map { first in rects.reduce(first) { $0.union($1) } }
            ?? CGRect(x: turn.asSeen(displaySize).width / 2, y: turn.asSeen(displaySize).height, width: 0, height: 0)
        return CallNotices(
            session: session, engine: center.engine, partnerName: participants.partnerName,
            callout: shownCallout, together: together, openCallout: openCallout,
            openTogether: openTogether, dismissTogether: dismissTogether, measured: { measured.notices = $0 })
            // A touch on a notice, such as Stop or Not now, starts the controls' wait to hide over.
            .simultaneousGesture(TapGesture().onEnded { hudTouches += 1 })
            .environment(\.callNoticeMaxWidth, width)
            .frame(width: width, alignment: .top)
            .fixedSize(horizontal: false, vertical: true)
            .modifier(CallChromePlacement(
                rect: CGRect(x: block.midX - width / 2, y: block.minY, width: width, height: block.height),
                turn: turn, display: displaySize))
    }

    /// The previews tucked away leave this tab at their side. A tap, or a pull in from the edge, brings them back.
    private func previewTab(at rect: CGRect) -> some View {
        let edge: HorizontalEdge = rect.midX < turn.asSeen(displaySize).width / 2 ? .leading : .trailing
        return PresenceTab(
            edge: edge, label: Text(.callsShowCameras), identifier: "calls.previewTab", hasWaitingNotice: false)
            .onTapGesture { untuckPreviews() }
            .accessibilityAddTraits(.isButton)
            .accessibilityAction { untuckPreviews() }
            // The tab's own space turns with it (`CallChromePlacement`), so the pull is already as the person sees it.
            .gesture(DragGesture(minimumDistance: 8).onEnded { value in
                let pulled = value.translation.width
                if (edge == .leading ? pulled : -pulled) > PresenceTab.size.width * 1.5 { untuckPreviews() }
            })
            // The pull is the tab's, not the swipe in from the right edge that opens Just us.
            .keepsVerticalDrags()
            .modifier(CallChromePlacement(rect: rect, turn: turn, display: displaySize))
            .transition(.move(edge: edge == .leading ? .leading : .trailing).combined(with: .opacity))
    }

    private func untuckPreviews() {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.callOverlay) { previewsTucked = false }
        hudTouches += 1
    }
}

// MARK: - Minimizing

extension CallScreen {
    /// The swipe down that shrinks the call starts on the stage or the background, never on a control. A
    /// pinch, a recording on the no-answer screen and a turned phone keep it off: turned, a drag down the
    /// screen runs sideways to the person, and the call went away at a drag across the picture.
    private var swipeMask: GestureMask {
        isPinching || followUp?.isBusy == true || isTurnedHUD ? .subviews : .all
    }

    /// In the window's space: the views it is on move down with `dragOffset`, so in their own space the finger
    /// went back up as the screen followed it, and the screen jumped between two places on every frame.
    private var swipeDown: some Gesture {
        DragGesture(minimumDistance: CallMinimizeSwipe.start, coordinateSpace: .global)
            .updating($isSwipingDown) { _, isSwiping, _ in isSwiping = true }
            .onChanged { value in
                dragOffset = max(0, value.translation.height)
            }
            .onEnded { value in
                swipeDownEnded = true
                let predicted = value.predictedEndTranslation
                if CallMinimizeSwipe.minimizes(translation: value.translation, predicted: predicted) {
                    shrink()
                } else {
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
                }
            }
    }

    private func swipeDownStopped() {
        defer { swipeDownEnded = false }
        guard !swipeDownEnded, dragOffset != 0 else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
    }

    private func shrink() {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { minimize() }
    }

    /// A drag the first finger started before the pinch never ends on its own, so it goes back.
    private func pinchChanged(_ pinching: Bool) {
        isPinching = pinching
        guard pinching, dragOffset != 0 else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
    }
}

// MARK: - Double-tap

extension CallScreen {
    private var canDoubleTapFlip: Bool {
        session.camera.isOn && !isPartnerScreenMain
    }

    /// A tap off the person's own big camera shows or hides the controls. While the person's camera is on
    /// (outside a big shared screen), `TapGesture(count: 2).exclusively(before:)` routes double-taps to
    /// `doubleTapped()` so only single taps reach here.
    private func screenTapped() {
        pendingToggle?.cancel()
        pendingToggle = nil
        toggleHUD()
    }

    private func doubleTapped() {
        pendingToggle?.cancel()
        pendingToggle = nil
        guard canDoubleTapFlip else { return }
        lastFlip = .now
        center.engine.flipCamera()
    }

    /// A tap on the person's own big camera focuses it there at once, and the controls stay. One the camera can't
    /// focus, such as the front camera's, shows or hides the controls while something else shares the screen, once
    /// a second tap can no longer come, so a double-tap that flips leaves them as they were. With the camera alone
    /// on the screen there is nothing else to show, so the controls stay.
    private func cameraTapped(focused: Bool) {
        let toggles = !focused && !stage.isAlone(.local)
            && lastFlip.map { .now - $0 >= CallDoubleTap.interval } ?? true
        pendingToggle?.cancel()
        pendingToggle = nil
        guard toggles else { return }
        pendingToggle = Task {
            try? await Task.sleep(for: CallDoubleTap.interval)
            guard !Task.isCancelled else { return }
            toggleHUD()
        }
    }
}

// MARK: - Moving the videos

extension CallScreen {
    private func bringForward(_ source: CallVideoSource) {
        changeStage(.spring(duration: 0.4, bounce: 0.12)) { stageOrder.bringForward(source, in: session) }
        hudTouches += 1
    }

    /// Turns like the Camera app.
    private func follow(_ wanted: CallTurn) {
        guard wanted != turn else { return }
        changeStage(PaeoniaMotion.stateChange) { turn = wanted }
    }

    /// Moves the videos with `animation`, or under Reduce Motion fades them out and back in at their
    /// new places.
    private func changeStage(_ animation: Animation, _ change: @escaping () -> Void) {
        guard reduceMotion else {
            withAnimation(animation, change)
            return
        }
        let fade = PaeoniaMotion.standardCurve(duration: 0.15)
        withAnimation(fade) {
            stageOpacity = 0
        } completion: {
            change()
            withAnimation(fade) { stageOpacity = 1 }
        }
    }
}

// MARK: - Photos

/// A camera's flash, once each time `count` goes up, that is for each photo either person takes.
struct CallPhotoFlash: View {
    let count: Int

    /// Dim Flashing Lights turns the flash into a faint glow that rises and fades.
    @Environment(\.accessibilityDimFlashingLights) private var dimsFlashes

    var body: some View {
        Color.white
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .keyframeAnimator(initialValue: 0.0, trigger: count) { flash, opacity in
                flash.opacity(opacity)
            } keyframes: { _ in
                if dimsFlashes {
                    CubicKeyframe(0.15, duration: 0.2)
                    CubicKeyframe(0, duration: 0.5)
                } else {
                    MoveKeyframe(0.7)
                    CubicKeyframe(0, duration: 0.35)
                }
            }
    }
}

// MARK: - Hiding the controls

extension CallScreen {
    private static let hudDelay = Duration.seconds(4)
    /// One spring for the controls' fade and for what falls to the corners and rises back.
    private static let hudFade = PaeoniaMotion.callOverlay

    /// Whether a tap may hide the controls. Someone who uses VoiceOver, Switch Control or Extra
    /// controls keeps them on screen, except over the partner's shared screen, where hiding them is how
    /// the screen fills the display. A tap hides them while the person's own camera is the big video too, as
    /// long as something else shares the screen (`cameraTapped`). Alone it never hides them (the developer,
    /// 2026-11-30). Zooming leaves them as they are (`isZooming`). A reconnect brings them back, except over a
    /// shared screen the person filled the display with, which stays full through a short drop, its picture
    /// blurred while it waits.
    private var canToggleHUD: Bool {
        guard hasMainVideo, !stage.isAlone(.local) else { return false }
        switch session.phase {
        case .active: break
        case .reconnecting where isPartnerScreenMain: break
        default: return false
        }
        return !session.isWaitingForMicrophone && (!showsControls || isPartnerScreenMain)
    }

    /// A finger zooms, on the slider or with a pinch. Hidden controls stay hidden, so the slider stays on the
    /// bottom edge under the finger, and shown ones wait to hide until it lets go. It never stops a tap, because
    /// a zoom whose end never arrived then left no tap that could hide them (the developer, 2026-12-01).
    private var isZooming: Bool {
        isAdjustingZoom || isPinching
    }

    /// The person's own camera fills the screen, alone or with another picture, which keeps its buttons
    /// from hiding by themselves. They want the zoom, the flashlight or the flip button there.
    /// A script's pin says to ignore an accessibility client (`CallHUDPin`).
    private var showsControls: Bool {
        pinnedHUD == nil && systemShowsControls
    }

    /// The wait never hides them over the partner's shared screen, which would then grow unasked, while the
    /// person's own camera is the big video, or while the ••• menu is open. Closing the menu starts the wait over.
    private var hidesHUDWhenIdle: Bool {
        canToggleHUD && pinnedHUD != .shown && !showsControls && !isPartnerScreenMain
            && !stage.fills(.local) && !isZooming && !isMoreOpen
    }

    private var showsHUD: Bool { !canToggleHUD || !isHUDHidden }

    private var sharedScreen: CallSharedScreenMode { showsHUD ? .fitted : .full }

    /// Any change to these starts the wait over.
    private struct HUDTimer: Equatable {
        let canToggle: Bool
        let hidesWhenIdle: Bool
        let isHidden: Bool
        let touches: Int
    }

    private func hideHUDWhenIdle() async {
        guard canToggleHUD else {
            // So they wait the full delay before hiding once hiding is allowed again.
            isHUDHidden = false
            return
        }
        guard hidesHUDWhenIdle, !isHUDHidden else { return }
        do {
            try await Task.sleep(for: Self.hudDelay)
        } catch {
            return
        }
        withAnimation(Self.hudFade) { isHUDHidden = true }
    }

    /// Like FaceTime, a tap hides shown controls at once and brings hidden ones back. Over the partner's
    /// shared screen the screen grows or shrinks with them, so under Reduce Motion it fades instead.
    private func toggleHUD() {
        guard canToggleHUD else { return }
        guard isPartnerScreenMain else {
            withAnimation(Self.hudFade) { isHUDHidden.toggle() }
            return
        }
        changeStage(Self.hudFade) { isHUDHidden.toggle() }
    }
}
