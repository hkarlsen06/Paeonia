import SwiftUI

/// The full call screen. The partner's face and name on both partners' petal colors, what the call is doing, their
/// local time, and the controls. During video one of up to three videos fills the screen, the partner's camera, their
/// shared screen or your own, and the others are previews in a corner you drag them to (`CallStageView`). A tap on a
/// preview makes it the big one. A swipe down, or the chevron, shrinks the call to the bubble, or to the ring pill
/// while the partner's call rings inside the app. The message button at the top right shrinks the call to its bubble
/// and slides "Just us" in over the app, as a tap on the partner's message notice does. Together, in the row at the
/// bottom, opens a menu of things to do together (`callTogetherMenu`). What the partner just did and the call's own
/// news show above the controls (`CallNotices`), because the partner's avatar and the app's banners are under the call.
/// Where the partner is shows as a pill (`CallPlacePill`), under the name, or in a video call under those notices,
/// where it stays while the controls hide. During video the controls fade out after a few seconds without a touch, so
/// nothing covers the video, and a tap brings them back. A tap hides them at once too, and a second brings them back,
/// except on the person's own back camera, where it focuses. What stays while the rest hides, the photo button, the
/// zoom slider, the previews and the pill, falls to the corners and the bottom edge (`CallHiddenCorners`).
/// While the person's own camera fills the screen alone, the controls never hide, because a tap there focuses.
/// The partner's shared screen is the other exception to the wait. While it is the
/// big video the controls stay until a tap, which hides them and the person's own preview and lets the screen fill the
/// display, with the partner's camera still in the corner (`CallSharedScreenMode`). Over any video, the
/// person's own camera has a row above the call's buttons, with the flip button at its end and, with the back camera
/// on, the flashlight and a zoom slider (`CallCameraControls`). A
/// pinch on the person's own camera zooms too. A double-tap on the person's own camera while it fills the screen flips
/// it, and one on the partner sends a heart (`CallDoubleTap`, `CallHeartPulse`). A phone held on its side turns the
/// videos and the symbols the way it is held, while the screen stays upright (`CallTurn`), and the top bar and the
/// camera row move to the edges that are the top and the bottom to the person (`CallTurnedHUD`). Each photo of
/// the call flashes the screen white and taps the phone, like a camera's shutter. In sleep mode the dark sleep screen
/// covers all of it while the call is under way (`CallSleepScreen`).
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
    @State private var dragOffset: CGFloat = 0
    /// The height of what sits under the face while the call runs. An ended call keeps it, so the
    /// face and the name stay put when the call ends.
    @State private var bottomHeight: CGFloat?
    /// The call's row of buttons, the bottom of `bottomHeight`.
    @State private var controlsRowHeight: CGFloat = 0
    /// The pill that says where the partner is, as it is drawn, so the previews can keep clear of it.
    @State private var placePillSize = CGSize.zero
    @State private var isHUDHidden = false
    /// Counts taps on the controls, so each one starts the wait before they hide again.
    @State private var hudTouches = 0
    @State private var isAdjustingZoom = false
    /// Two fingers pinch the person's own camera. The swipe down can't see the second finger, so it
    /// is off meanwhile.
    @State private var isPinching = false
    @State private var doubleTap = CallDoubleTap()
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

    /// The width of the call's buttons' row, which the rotate-screen button over its end lines up with.
    @State private var bottomWidth: CGFloat = 0

    /// Between the controls and the bottom of the safe area.
    nonisolated static let bottomPadding = PaeoniaSpacing.space24

    private var isEnded: Bool {
        if case .ended = session.phase { return true }
        return false
    }

    private var isUnderWay: Bool {
        switch session.phase {
        case .active, .reconnecting: true
        default: false
        }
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
    /// edge (`CallHiddenCorners`).
    private var makesRoomForControls: Bool {
        showsHUD || (reduceMotion && !isPartnerScreenMain)
    }

    /// What stays while the controls hide: the photo button, the camera group of the back camera while it is
    /// big, and the pill.
    private var kept: CallKept {
        CallKept(
            capture: hasPhotoButton, slider: keepsCameraGroup, pillClearance: pillClearance, center: bottomCenter,
            pill: hasMainVideo && !showsHUD && shownPlace != nil ? placePillSize : .zero)
    }

    /// The camera group stays while the controls hide only while the person's own camera is big. Over a preview
    /// it would push the pill up over the partner's face.
    private var keepsCameraGroup: Bool {
        hasCameraRow && center.backCamera?.zoom != nil && stage.fills(.local)
    }

    /// Where the camera group and the pill center along the bottom edge as the person sees it: on the gap
    /// between two pictures side by side on a turned screen, within the room the turned row has.
    private var bottomCenter: CGFloat {
        let seen = turn.asSeen(displaySize)
        let room = turn.asSeen(turnedTitleMargins(controlsHeight: (bottomHeight ?? 0) - cameraRowRoom))
        return CallHiddenCorners.center(
            seam: CallStageLayout.seam(stage, session: session, seen: seen, held: turn), seen: seen,
            room: (room.leading, room.trailing))
    }

    /// The whole display: `screenSize` leaves out the safe area.
    private var displaySize: CGSize {
        CGSize(
            width: screenSize.width + safeArea.leading + safeArea.trailing,
            height: screenSize.height + safeArea.top + safeArea.bottom)
    }

    private var displayRadius: CGFloat {
        CallDisplayCorner.radius(of: displaySize)
    }

    /// A pill that would share the bottom edge with a preview in a bottom corner lifts the preview above it.
    private var pillClearance: CGFloat {
        guard hasMainVideo, shownPlace != nil, previewCorner.vertical == .bottom, !stage.previews.isEmpty,
              placePillSize.width > 0
        else { return 0 }
        let width = stage.previews.map { $0.previewSize(in: session, sideways: turn.isSideways).width }.max() ?? 0
        let room = turn.asSeen(displaySize).width / 2 - CallHiddenCorners.edge - width
        let overlaps = placePillSize.width / 2 + PaeoniaSpacing.space8 > room
        return overlaps ? placePillSize.height + PaeoniaSpacing.space8 : 0
    }

    /// How far the name's block keeps from the top bar or the controls while no video fills the screen: clear of
    /// the column of previews at that edge of the screen, which sits a gap in from them, so the block moves aside
    /// as the partner's tile does in FaceTime with their camera off. The previews are laid out as the person holds
    /// the phone, so on a turned phone their corner and their column turn onto the screen. At the bottom the
    /// previews also sit above the rotate-screen button.
    private func identityClearance(from edge: VerticalEdge) -> CGFloat {
        let corner = turn.onScreen(previewCorner)
        guard !hasMainVideo, corner.vertical == edge, !stage.previews.isEmpty else {
            return PaeoniaSpacing.space24
        }
        let sizes = stage.previews.map { $0.previewSize(in: session, sideways: turn.isSideways) }
        let gaps = CallStageLayout.previewGap * CGFloat(sizes.count - 1)
        let column = turn.isSideways
            ? sizes.map(\.width).max() ?? 0
            : sizes.map(\.height).reduce(0, +) + gaps
        let lift = edge == .bottom ? marginControlsHeight - (bottomHeight ?? 0) : 0
        return lift + column + 2 * PaeoniaSpacing.space16
    }

    /// The person's own camera sends, so the row of its controls shows over every video, hidden or not.
    private var hasCameraRow: Bool {
        stage.sources.contains(.local)
    }

    private var hasPhotoButton: Bool {
        isUnderWay && photoLayout != nil
    }

    /// A phone on its side lays the top bar and the camera row along the edges that are the top and the
    /// bottom to the person (`CallTurnedHUD`).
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
        // The taps only hide and show the controls, except on the person's own big camera, where a tap
        // focuses and the controls stay (`canToggleHUD`). VoiceOver and Switch Control reach the same
        // toggle on the big shared screen, the only place where they hide the controls.
        ZStack {
            // A video covers it, so it stops drifting meanwhile.
            CallScreenBackground(isMoving: !hasMainVideo)
                .gesture(swipeDown, including: swipeMask)
            CallScreenStage(
                engine: center.engine, session: session, order: stageOrder, partnerName: participants.partnerName,
                partnerPhoto: participants.partnerProfilePhotoAssetID, makesRoomForControls: makesRoomForControls,
                controlsHeight: marginControlsHeight, title: turnedTitle, kept: kept, safeArea: safeArea,
                turn: turn, corner: cornerBinding, sharedScreen: sharedScreen,
                toggleSharedScreen: isPartnerScreenMain && canToggleHUD ? { toggleHUD() } : nil,
                bringForward: bringForward, zoom: center.backCamera?.zoom, onPinch: pinchChanged,
                onCameraTap: cameraTapped(at:focused:), fade: { changeStage(PaeoniaMotion.stateChange, $0) })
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
            hud
                .environment(\.callTurn, turn)
            if isTurnedHUD {
                turnedHUD
            }
            turnButtonCorner
            if session.offersFollowUp, let followUp, followUp.isVideoOpen, let video = followUp.video {
                CallVideoMessageRecorder(model: video, send: followUp.sendVideo, close: followUp.closeVideo)
                    .transition(.opacity)
            }
        }
        // Buttons and the callout win their own taps. While the controls are hidden they take
        // none, so the first tap only brings them back.
        .onGeometryChange(for: EdgeInsets.self, of: { $0.safeAreaInsets }, action: { safeArea = $0 })
        .onGeometryChange(for: CGSize.self, of: { $0.size }, action: { screenSize = $0 })
        .contentShape(.rect)
        // Hides with the controls, as in full-screen video, so the photo button's corner is clear.
        .statusBarHidden(!makesRoomForControls)
        .gesture(SpatialTapGesture().onEnded { screenTapped(at: $0.location) })
        .callSleepScreen(
            session: session, engine: center.engine, partnerName: participants.partnerName,
            partnerTimeZone: center.partnerTimeZone, minimize: shrink)
        .offset(y: dragOffset)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: session)
        .animation(reduceMotion ? nil : PaeoniaMotion.callOverlay, value: shownCallout)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: shownPlace)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: center.backCamera != nil)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: followUp?.isVideoOpen)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: shownTurnChoice)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: turnButtonFalls)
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
        .onAppear { isHUDHidden = pinnedHUD == .hidden }
        // agent-device lists accessibility-hidden controls too, so a script reads the state here (`CallHUDPin`).
        .overlay(alignment: .topLeading) {
            if pinnedHUD != nil {
                Color.clear.frame(width: 1, height: 1)
                    .accessibilityElement()
                    .accessibilityIdentifier("calls.hud")
                    .accessibilityLabel(Text(verbatim: showsHUD ? "shown" : "hidden"))
            }
        }
        .callTogetherMenu(isShown: $isTogetherShown, engine: center.engine, isUnderWay: isUnderWay,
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

    /// The rotate-screen button sits over the camera row's end, on the center line of the flip button and the
    /// end button, with the row's gap, so the previews keep that much more of the bottom.
    private static let turnButtonRoom = PaeoniaSpacing.compactButtonHeight + PaeoniaSpacing.space16

    /// What the camera row takes of the stack's height, with its gap to the call's buttons.
    private var cameraRowRoom: CGFloat {
        hasCameraRow ? PaeoniaSpacing.compactButtonHeight + PaeoniaSpacing.space16 : 0
    }

    /// The height of what the previews and the top bar keep out of at the bottom: the controls, the camera row and
    /// the rotate-screen button.
    private var marginControlsHeight: CGFloat {
        (bottomHeight ?? 0) + (shownTurnChoice == nil ? 0 : Self.turnButtonRoom)
    }

    /// What the turned top bar keeps out of at the screen's bottom. The rotate-screen button sits on the end
    /// button's side. Turned left, the bar's photo and more buttons end on that side, so they keep its room.
    /// Turned right, the name ends there on the other side, and keeping the room would push it into the pictures.
    private var turnedTitleControlsHeight: CGFloat {
        turn == .left ? marginControlsHeight : bottomHeight ?? 0
    }

    /// While the controls hide, the rotate-screen button stays where it is with them shown, unless something that
    /// stays takes its place: the previews in the bottom corner on its side, which a preview of any size would reach,
    /// or, on a phone turned right, the camera group along the edge that is the bottom to the person, which crosses
    /// it. It then falls beside the photo button, in the top trailing corner as the person sees the screen
    /// (`turnButtonCorner`).
    private var turnButtonFalls: Bool {
        guard shownTurnChoice != nil, !makesRoomForControls else { return false }
        let previewsTakeIt = !stage.previews.isEmpty
            && turn.onScreen(previewCorner) == CallPreviewCorner(vertical: .bottom, horizontal: .trailing)
        return previewsTakeIt || (turn == .right && keepsCameraGroup)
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

    private var hud: some View {
        VStack(spacing: 0) {
            if !isTurnedHUD { topBar }
            if hasMainVideo {
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: identityClearance(from: .top))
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
                Spacer(minLength: identityClearance(from: .bottom))
            }
            bottom
                .frame(maxWidth: PaeoniaSpacing.focusedContentWidth)
        }
        // The top bar spans the screen, so on an iPad it lines up with the previews in its corners.
        .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
        .padding(.bottom, Self.bottomPadding)
    }

    private var turnedHUD: some View {
        CallTurnedHUD(
            turn: turn, margins: turnedTitleMargins(controlsHeight: turnedTitleControlsHeight), showsHUD: showsHUD,
            hasScrim: !isPartnerScreenMain,
            fallen: !makesRoomForControls ? CallTurnedHUD.Fallen(kept: kept, displayRadius: displayRadius) : nil,
            placePill: showsHUD ? nil : shownPlace, openPlace: openPlace, rowCenter: bottomCenter,
            pillSize: $placePillSize
        ) {
            HStack(alignment: .callTitleMiddle, spacing: PaeoniaSpacing.space12) {
                minimizeButton
                videoTitle
            }
            .callHUD(isShown: showsHUD)
        } buttons: {
            topBarButtons(captureOffset: $0)
        } row: {
            if hasCameraRow, groupFallsAlongSeenBottom, keepsCameraGroup {
                cameraRow(keepsGroup: true, alignsToCallButtons: false)
            }
        }
    }

    /// Pointing at the charging port, because the call shrinks down the screen there, so on a turned phone it
    /// turns back against the top bar it sits in.
    private var minimizeButton: some View {
        Button(action: shrink) {
            Image(systemName: "chevron.down")
                .font(.system(size: 17, weight: .semibold))
                .rotationEffect(isTurnedHUD ? -turn.angle : .zero)
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: PaeoniaSpacing.compactButtonHeight))
        .accessibilityLabel(Text(.callsMinimize))
        .accessibilityIdentifier("calls.minimize")
    }

    private var topBar: some View {
        HStack(alignment: .top, spacing: PaeoniaSpacing.space12) {
            HStack(alignment: .top, spacing: PaeoniaSpacing.space12) {
                minimizeButton

                if hasMainVideo, !turn.isSideways {
                    videoTitle
                }
            }
            .callHUD(isShown: showsHUD)
            Spacer(minLength: 0)
            if !isTurnedHUD {
                topBarButtons(captureOffset: uprightCaptureOffset)
            }
        }
        // Without it the chevron's accessibility frame spans the whole row once the buttons sit in it,
        // so VoiceOver outlines the row and a tap at the frame's middle misses.
        .accessibilityElement(children: .contain)
        .padding(.top, PaeoniaSpacing.space8)
    }

    /// The photo button falls from the bar to the top trailing corner while the controls hide.
    private var uprightCaptureOffset: CGSize {
        guard !makesRoomForControls else { return .zero }
        return CallHiddenCorners.captureOffset(
            trailing: safeArea.trailing + PaeoniaSpacing.screenHorizontalPadding + CallHiddenCorners.button
                + PaeoniaSpacing.space8,
            top: safeArea.top + PaeoniaSpacing.space8, displayRadius: displayRadius)
    }

    @ViewBuilder
    private func topBarButtons(captureOffset: CGSize) -> some View {
        if isUnderWay {
            CallTopBarButtons(
                session: session, engine: center.engine, partnerName: participants.partnerName,
                photo: photoLayout, canOpenChat: canOpenChat,
                openChat: { openCallout(.place(.chat(.couple))) }, showsMenu: showsHUD,
                captureOffset: captureOffset, setMenuOpen: { isMoreOpen = $0 })
                .transition(.opacity)
        }
    }

    /// While the controls hide on a phone on its side, the camera group that stays runs along the edge that is the
    /// bottom to the person (`CallTurnedHUD`), and the row over the call's buttons is empty.
    private var groupFallsAlongSeenBottom: Bool {
        isTurnedHUD && !makesRoomForControls
    }

    private func cameraRow(keepsGroup: Bool = false, alignsToCallButtons: Bool = true) -> some View {
        CallCameraControls(
            center: center, session: session, showsButtons: showsHUD,
            keepsGroup: keepsGroup || (keepsCameraGroup && !groupFallsAlongSeenBottom),
            onZoomEditingChanged: { isAdjustingZoom = $0 }, alignsToCallButtons: alignsToCallButtons
        )
            // Upright, the slider falls to the bottom edge. A turned row is along it already.
            .offset(y: makesRoomForControls || isTurnedHUD ? 0 : controlsRowHeight + PaeoniaSpacing.space16
                + Self.bottomPadding + safeArea.bottom - CallHiddenCorners.edge)
            .transition(.opacity)
    }

    @ViewBuilder
    private var bottom: some View {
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
                        .padding(.bottom, PaeoniaSpacing.space16)
                        .transition(.opacity)
                }
                VStack(spacing: PaeoniaSpacing.space16) {
                    if hasCameraRow {
                        cameraRow()
                    }
                    // swiftlint:disable:next accessibility_trait_for_button
                    controls
                        .simultaneousGesture(TapGesture().onEnded { hudTouches += 1 })
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { controlsRowHeight = $0 }
                        .callHUD(isShown: showsHUD)
                }
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { bottomWidth = $0 }
                .overlay(alignment: .topTrailing) { turnButtonAtPlace }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomHeight = $0 }
            .overlay(alignment: .top) { noticesView }
        }
    }

    private var shownCallout: PresenceCallout? {
        isEnded ? nil : callout
    }

    /// Above the controls, with no height of its own, so nothing on the screen moves for it. While the
    /// controls are hidden it moves down into their room, like the previews, and back up when they
    /// show again. While the controls hide, the pill that says where the partner is sits under the notices,
    /// in the middle, on the bottom edge.
    private var noticesView: some View {
        let placement = pillPlacement
        return ZStack {
            CallNotices(
                session: session, engine: center.engine, partnerName: participants.partnerName,
                callout: shownCallout, together: together, openCallout: openCallout,
                openTogether: openTogether, dismissTogether: dismissTogether)
                .frame(height: 0, alignment: .bottom)
                .offset(y: placement.noticesBottom)
            pillRow
                .frame(height: 0, alignment: .bottom)
                .offset(y: placement.pillBottom)
        }
    }

    /// The pill on the bottom edge of a video call while the controls hide. While they show, the place is in
    /// the top bar's status line (`CallTitlePlace`), in every layout.
    private var hudPlacePill: PresencePlacePill.Content? {
        hasMainVideo && !showsHUD && !turn.isSideways ? shownPlace : nil
    }

    private var pillPlacement: CallPlacePillPlacement {
        CallPlacePillPlacement(
            pillHeight: hudPlacePill == nil ? nil : placePillSize.height,
            makesRoomForControls: makesRoomForControls, bottomHeight: bottomHeight ?? 0,
            controlsRowHeight: controlsRowHeight,
            besideFlip: center.backCamera == nil && hasCameraRow, safeBottom: safeArea.bottom,
            keptRow: kept.slider ? CallHiddenCorners.sliderRoom : 0)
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
                CallControls(session: session, engine: center.engine) { isTogetherShown = true }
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
    /// the microphone, so that one opens Settings.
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
        case .ended(.noAnswer), .ended(.couldNotRing):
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
            Text(verbatim: participants.partnerName)
                .font(PaeoniaTypography.sectionTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .lineLimit(1)
                .alignmentGuide(.callTitleMiddle) { $0[.bottom] + PaeoniaSpacing.space2 / 2 }
            HStack(spacing: PaeoniaSpacing.space8) {
                CallStatusLine(
                    phase: session.phase, direction: session.direction, isVideo: session.isVideo,
                    font: PaeoniaTypography.caption)
                if showsHUD, let place = shownPlace {
                    CallTitlePlace(content: place, open: openPlace)
                        .transition(.opacity)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("calls.title")
        .transition(.opacity)
    }

    /// The pill in the middle, and the turn button at the end that turns into the top edge's end beside
    /// the controls (`CallTurnedHUD`), so it stays put through a turn. A preview in that bottom corner, or
    /// the flip button, sends it to the other end.
    private var pillRow: some View {
        ZStack {
            if let pill = hudPlacePill {
                CallPlacePill(content: pill, open: openPlace)
                    // It shows only over the video while the controls hide, so it never draws glass.
                    .environment(\.paeoniaGlassMode, .plain)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { placePillSize = $0 }
                    .transition(.scale(scale: 0.8, anchor: .bottom).combined(with: .opacity))
            }
        }
        .frame(maxWidth: .infinity, minHeight: PresencePlacePill.height + 2 * PresencePlacePill.tapMargin)
    }

    /// The rotate-screen button over the end of the camera row, on the center line of the flip button and the end
    /// button, with the row's gap to what is under it. It shows with the controls hidden as well.
    @ViewBuilder
    private var turnButtonAtPlace: some View {
        if let choice = shownTurnChoice, !turnButtonFalls {
            CallTurnButton(choice: choice, toggle: toggleTurn)
                .environment(\.paeoniaGlassMode, showsHUD ? .glass : .plain)
                // The end button's column is a fifth of the row, and its center is half a column in.
                .padding(.trailing, bottomWidth / 10 - PaeoniaSpacing.compactButtonHeight / 2)
                .offset(y: -Self.turnButtonRoom)
        }
    }

    /// The rotate-screen button where a preview in its place sends it: the top trailing corner as the person sees
    /// the screen, level with the photo button and `CallHiddenCorners.clearance` from it, where the ••• menu was.
    private var turnButtonCorner: some View {
        GeometryReader { proxy in
            if let choice = shownTurnChoice, turnButtonFalls {
                let seen = turn.asSeen(proxy.size)
                let inset = CallHiddenCorners.captureInset(displayRadius: displayRadius)
                let button = PaeoniaSpacing.compactButtonHeight
                let middle = CGPoint(
                    x: seen.width - inset - button - CallHiddenCorners.clearance - button / 2, y: inset + button / 2)
                let moved = turn.onScreen(CGPoint(x: middle.x - seen.width / 2, y: middle.y - seen.height / 2))
                CallTurnButton(choice: choice, toggle: toggleTurn)
                    .environment(\.paeoniaGlassMode, showsHUD ? .glass : .plain)
                    .position(x: proxy.size.width / 2 + moved.x, y: proxy.size.height / 2 + moved.y)
            }
        }
        .ignoresSafeArea()
    }

    /// Where the turned top edge's row may run, on screen (`CallTurnedHUD`). It starts where the previews
    /// do under the chevron's row, and ends where the upright pill's row is, so the turn button keeps its
    /// spot through a turn. Its buttons center on the line of the call button at that end of the row.
    private func turnedTitleMargins(controlsHeight: CGFloat) -> EdgeInsets {
        let shown = CallStageLayout.margins(safeArea: safeArea, controlsHeight: controlsHeight)
        let inset = turnedTitleInset
        return EdgeInsets(
            top: shown.top, leading: turn == .right ? inset : shown.leading,
            bottom: shown.bottom - PresencePlacePill.tapMargin, trailing: turn == .left ? inset : shown.trailing)
    }

    /// How far in from the screen's side the turned top bar starts, so its buttons center on the line of the call
    /// button at that end of the row: the row is centered, and each button centers in a fifth of it.
    private var turnedTitleInset: CGFloat {
        guard bottomWidth > 0 else { return PaeoniaSpacing.screenHorizontalPadding }
        return (screenSize.width - bottomWidth) / 2 + bottomWidth / 10 - PaeoniaSpacing.compactButtonHeight / 2
    }

    private var turnedTitle: CallStageLayout.TurnedTitle? {
        isTurnedHUD ? CallStageLayout.TurnedTitle(turn: turn, inset: turnedTitleInset) : nil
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
            .onChanged { value in
                dragOffset = max(0, value.translation.height)
            }
            .onEnded { value in
                let predicted = value.predictedEndTranslation
                if CallMinimizeSwipe.minimizes(translation: value.translation, predicted: predicted) {
                    shrink()
                } else {
                    withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
                }
            }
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
    /// The first tap shows or hides the controls at once, so a single tap never waits. A second tap
    /// close by toggles them back, so they end as they were, and does what a double-tap on the big
    /// video does.
    private func screenTapped(at location: CGPoint) {
        let isDouble = doubleTap.isSecondTap(at: location)
        toggleHUD()
        guard isDouble, let action = doubleTapAction else { return }
        action()
    }

    /// A tap on the person's own big camera focuses it there, and the controls stay, so only a double-tap
    /// does more. One the camera can't focus, such as the front camera's, is a tap anywhere else while
    /// something else shares the screen. With the camera alone on the screen there is no anywhere else, so
    /// the controls stay.
    private func cameraTapped(at location: CGPoint, focused: Bool) {
        let isDouble = doubleTap.isSecondTap(at: location)
        if !focused, !stage.isAlone(.local) { toggleHUD() }
        guard isDouble else { return }
        center.engine.flipCamera()
    }

    /// Sends a heart on the partner's video, and flips the person's own camera while it is the big
    /// video. A double-tap on a preview would make every swap wait, and the partner's shared screen
    /// grows and shrinks with each tap.
    private var doubleTapAction: (() -> Void)? {
        switch stage.main {
        case .partner: { center.engine.sendHeart() }
        case .local: { center.engine.flipCamera() }
        case .partnerScreen, nil: nil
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

    var body: some View {
        Color.white
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .keyframeAnimator(initialValue: 0.0, trigger: count) { flash, opacity in
                flash.opacity(opacity)
            } keyframes: { _ in
                MoveKeyframe(0.7)
                CubicKeyframe(0, duration: 0.35)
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
    /// 2026-11-30). Zooming leaves them as they are (`isZooming`).
    private var canToggleHUD: Bool {
        guard hasMainVideo, !stage.isAlone(.local), case .active = session.phase else { return false }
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

private extension View {
    func callHUD(isShown: Bool) -> some View {
        modifier(CallHUDVisibility(isShown: isShown))
    }
}

/// Hidden controls keep their place, so nothing moves when they come back. Once they have faded out their glass
/// goes too (`PaeoniaGlassMode.off`), because glass nobody sees can still sample the video under it.
private struct CallHUDVisibility: ViewModifier {
    let isShown: Bool

    @State private var hasFaded = false

    func body(content: Content) -> some View {
        content
            .transformEnvironment(\.paeoniaGlassMode) { mode in
                if !isShown, hasFaded { mode = .off }
            }
            .opacity(isShown ? 1 : 0)
            .allowsHitTesting(isShown)
            .accessibilityHidden(!isShown)
            .task(id: isShown) {
                hasFaded = false
                guard !isShown else { return }
                do {
                    try await Task.sleep(for: .seconds(2 * PaeoniaMotion.callOverlayDuration))
                } catch {
                    return
                }
                hasFaded = true
            }
    }
}
