import SwiftUI

/// The videos of the call screen (`CallStage`). The big one fills the stage, or for the partner's
/// shared screen fits beside the previews until the call screen asks for it full (`CallSharedScreenMode`),
/// when only the partner's camera stays over it. While this person sends both cameras to a partner who
/// sends one, the two videos share the screen instead. A video of two cameras draws each in its
/// own tile (`CallTileArrangement`).
/// The others are previews in the person's corner (`CallPreviewCorner`). A tap on a preview makes it the
/// big one, and the big one takes the preview's place. A drag moves the previews together to any corner,
/// as in FaceTime, and a fitted shared screen moves to the side they leave. Pushed over the left or right edge
/// they tuck away there (`CallBubblePlacement.tuck`), and the call screen's tab brings them back. A drag throws
/// the inset of this person's two cameras to any corner of their main picture. Each video keeps its one view
/// through every swap, so a paused partner's last frame stays on screen. A pinch on the picture of their back
/// camera zooms it. A tap on their own camera while it is the big video focuses it there (`CallFocusRing`), and a
/// double-tap on any camera's big picture flips their camera.
struct CallStageView: View {
    let engine: any CallEngineActions
    let session: CallSession
    let stage: CallStage
    let partnerName: String
    /// The partner's photo, which their tile shows while their camera is off.
    let partnerPhoto: UUID?
    /// Where the stage shows in the window.
    let frame: CGRect
    /// The controls over the stage, which the pictures keep clear of.
    let chrome: CallOverlayChrome
    let turn: CallTurn
    @Binding var corner: CallPreviewCorner
    /// The previews are tucked away at their corner's side.
    @Binding var isTucked: Bool
    let sharedScreen: CallSharedScreenMode
    /// Fills the display with the big shared screen, or fits it back beside the previews. VoiceOver and
    /// Switch Control reach it on that tile. Nil while the controls can't hide, such as before the call connects.
    let toggleSharedScreen: (() -> Void)?
    let bringForward: (CallVideoSource) -> Void
    /// The back camera's zoom while it sends. Nil while a pinch can't zoom.
    let zoom: CameraZoom?
    /// A pinch on the picture of the person's back camera started (true) or ended (false).
    let onPinch: (Bool) -> Void
    /// A tap on a camera's big picture, saying whether the person's own camera focused there.
    let onCameraTap: (Bool) -> Void
    /// A double-tap on a camera's big picture, which flips the person's camera.
    let onCameraDoubleTap: () -> Void
    /// A tap on the viewfinder's front-camera toggle resets the controls' wait to hide.
    var touched: () -> Void = {}

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset = CGSize.zero
    @GestureState private var isDragging = false
    @GestureState private var isMovingInset = false
    /// Where the person threw the inset, or nil while it sits where it starts.
    @State private var insetCorner: CallPreviewCorner?
    @State private var insetOffset = CGSize.zero
    /// The zoom when the pinch began, while one runs. A gesture state, so a pinch that is cancelled
    /// also lets go.
    @GestureState private var pinchStart: Double?

    static let space = "callStage"

    var body: some View {
        let layout = CallStageLayout(
            stage: stage, session: session, in: frame, chrome: chrome, corner: corner, turn: turn,
            sharedScreen: sharedScreen, insetCorner: insetCorner)
        // A hidden preview keeps a place, because each picture keeps its one view.
        let isOverScreen = stage.main == .partnerScreen
        ZStack {
            if let backdrop = layout.backdrop {
                CallVideoBackdrop(engine: engine, video: backdrop.video)
                    .id(backdrop.video)
                    .modifier(CallTilePlacement(
                        center: backdrop.center, size: backdrop.size, degrees: turn.angle.degrees,
                        corners: RectangleCornerRadii(), isOutlined: false, layer: -1, trade: nil))
                    .transition(.opacity)
            }
            ForEach(stage.videos(in: session), id: \.self) { video in
                if let cell = layout.videos[video] {
                    let isHidden = !stage.fills(video.source) && isOverScreen && sharedScreen.hides(video.source)
                    let main = cell.isInset ? layout.videos[session.arrangement(of: video.source).main] : nil
                    self.tile(video, at: cell, beside: main ?? cell, isHidden: isHidden, previews: layout.previews)
                }
            }
            frontCameraToggle(in: layout, isOverScreen: isOverScreen)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .animation(reduceMotion ? nil : PaeoniaMotion.callSlide, value: CallStageCameras(session).pairs)
        // The pictures grow or shrink into a new shape as the frames of it arrive, such as when a phone turns.
        .animation(reduceMotion ? nil : PaeoniaMotion.callOverlay, value: Self.frameShapes(session))
        .animation(reduceMotion ? nil : PaeoniaMotion.callOverlay, value: session.localViewfinderFraming)
        .coordinateSpace(.named(Self.space))
        .modifier(CallPartnerFramingReport(
            engine: engine, callID: session.id, surface: .stage,
            framing: session.isPartnerCameraOn && (stage.fills(.partner) || !isTucked)
                ? layout.partnerFraming(in: frame, turn: turn) : nil))
        // A pinch, a system gesture or a lost touch can cancel a throw without calling onEnded.
        .onChange(of: isDragging) { _, moving in
            if !moving, dragOffset != .zero { withAnimation(throwAnimation) { dragOffset = .zero } }
        }
        .onChange(of: isMovingInset) { _, moving in
            if !moving, insetOffset != .zero { withAnimation(throwAnimation) { insetOffset = .zero } }
        }
        .onChange(of: pinchStart != nil) { _, isPinching in onPinch(isPinching) }
    }

    @ViewBuilder
    private func frontCameraToggle(in layout: CallStageLayout, isOverScreen: Bool) -> some View {
        if let button = layout.frontCameraButton {
            let isHidden = button.isOnPreview && (isTucked || (isOverScreen && sharedScreen.hides(.local)))
            let offset = button.isOnPreview ? dragOffset : .zero
            let isFrontOn = session.camera.mode.isBoth && session.localCameras.plan.bothBlock == nil
            CallFrontCameraButton(isOn: isFrontOn, size: button.size) {
                engine.toggleFrontCamera()
                touched()
            }
            .rotationEffect(turn.angle)
            .position(x: button.center.x + offset.width, y: button.center.y + offset.height)
            .zIndex(button.isOnPreview ? 2 : 1)
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(true, isEnabled: isHidden)
            .transition(.opacity)
        }
    }

    /// One structure for the big video and a preview, so a swap moves the same view instead of
    /// building a new one. The picture that fills its video's tile carries the video's controls.
    private func tile(
        _ video: CallStageVideo, at cell: CallStageLayout.VideoTile, beside side: CallStageLayout.VideoTile,
        isHidden: Bool, previews: CGRect?
    ) -> some View {
        let source = video.source
        let isBig = stage.fills(source)
        let isPrimary = session.arrangement(of: source).main == video
        let throwsInset = isBig && cell.isInset
        let offset = throwsInset ? insetOffset : isBig ? .zero : dragOffset
        let swaps = isBig ? GestureMask.none : .all
        let toggles = stage.main == source && source == .partnerScreen ? toggleSharedScreen : nil
        // A preview, and the big shared screen while it can toggle, get the button trait below. The
        // big video takes no tap of its own. The small picture over the big one swaps places with it.
        let pinches = session.lens(of: video) == .back && zoom != nil
        let swapsPictures = isBig && cell.isInset
        return CallStageTile(
            engine: engine, video: video, session: session, partnerName: partnerName, partnerPhoto: partnerPhoto)
            // The video view takes no touches, so the tile needs a shape of its own.
            .contentShape(.rect)
            // A camera's big picture takes its own taps, so a double-tap flips without the call screen's tap
            // stealing a tap on a preview. The big shared screen leaves its taps to the call screen.
            .modifier(CallBigCameraTaps(
                engine: engine, isOn: isBig && !cell.isInset && source != .partnerScreen && session.camera.isOn,
                focuses: isBig && source == .local && isPrimary, size: cell.size,
                onTap: onCameraTap, onDoubleTap: onCameraDoubleTap))
            .gesture(TapGesture().onEnded { bringForward(source) }, including: swaps)
            .gesture(TapGesture().onEnded { swap() }, including: swapsPictures ? .all : .subviews)
            .gesture(drag(previews), including: swaps)
            .gesture(insetDrag(in: onScreen(side)), including: throwsInset ? .all : .subviews)
            // Before the drag and the call screen's swipe down, which see only one finger.
            .highPriorityGesture(pinch, including: pinches ? .all : .subviews)
            .modifier(CallStageTileAccessibility(
                video: video, partnerName: partnerName, isPrimary: isPrimary, value: accessibilityValue(of: video),
                hint: accessibilityHint(isMain: isBig, toggles: toggles != nil, swaps: swapsPictures),
                isButton: !isBig || toggles != nil || swapsPictures,
                onActivate: { if !isBig { bringForward(source) } else if swapsPictures { swap() } else { toggles?() } },
                onFlip: { flip() }, onHide: isBig ? nil : { tuck() }))
            .modifier(CallTilePlacement(
                center: CGPoint(x: cell.center.x + offset.width, y: cell.center.y + offset.height),
                size: cell.size, degrees: turn.angle.degrees, corners: cell.corners,
                isOutlined: !isBig || cell.isInset, layer: isBig ? 0 : 1, trade: cell.trade))
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(true, isEnabled: isHidden)
            .transition(transition(of: video, at: cell, beside: side))
    }

    /// A phone's second camera slides in and out (`CallTileSlide`). A scale here would grow the whole
    /// stage around its middle, so any other picture only fades.
    private func transition(
        of video: CallStageVideo, at cell: CallStageLayout.VideoTile, beside side: CallStageLayout.VideoTile
    ) -> AnyTransition {
        guard !reduceMotion, !session.arrangement(of: video.source).isWhole else { return .opacity }
        return CallTileSlide.transition(of: onScreen(cell), beside: onScreen(side), in: frame.size)
    }

    private func onScreen(_ cell: CallStageLayout.VideoTile) -> CGRect {
        let size = turn.isSideways ? CGSize(width: cell.size.height, height: cell.size.width) : cell.size
        return CGRect(
            x: cell.center.x - size.width / 2, y: cell.center.y - size.height / 2, width: size.width,
            height: size.height)
    }

    /// Each camera picture's shape, as its latest frame has it, to the hundredth.
    private static func frameShapes(_ session: CallSession) -> [Int?] {
        CallCameraLane.allCases.flatMap { lane in
            [session.localAspectRatios[lane], session.partnerPictures[lane].aspectRatio]
                .map { ratio in ratio.map { Int(($0 * 100).rounded()) } }
        }
    }

    private func flip() { engine.flipCamera() }

    private func swap() { engine.swapCameras() }

    private func accessibilityHint(isMain: Bool, toggles: Bool, swaps: Bool) -> Text {
        if !isMain { return Text(.callsPreviewHint) }
        if swaps { return Text(.callsInsetHint) }
        guard toggles else { return Text(verbatim: "") }
        return switch sharedScreen {
        case .fitted: Text(.callsPartnerScreenFillHint)
        case .full: Text(.callsPartnerScreenShowButtonsHint)
        }
    }

    /// What VoiceOver says about a video while it waits for frames or its camera is paused.
    private func accessibilityValue(of video: CallStageVideo) -> Text {
        switch video {
        case let .partner(lane):
            CallPartnerVideoCover.accessibilityValue(of: session, lane: lane, partnerName: partnerName)
        case .partnerScreen: CallPartnerScreenCover.accessibilityValue(of: session, partnerName: partnerName)
        case let .local(lane):
            if session.localCameras.sending.states[lane] == .paused {
                Text(.callsYourCameraPaused)
            } else {
                Text(verbatim: "")
            }
        }
    }

    /// Zooms the back camera from where it was when the pinch began, within its range. The slider
    /// reads the same zoom, so it follows.
    private var pinch: some Gesture {
        MagnifyGesture()
            .updating($pinchStart) { value, start, _ in
                guard let zoom else { return }
                let from = start ?? zoom.factor
                start = from
                engine.setBackCameraZoom(zoom.clamped(from * value.magnification))
            }
    }

    private var throwAnimation: Animation? { reduceMotion ? nil : PaeoniaMotion.callTileRelease }

    /// Moves the inset over its main picture at `main`, on screen, and settles it in the corner of that picture
    /// the throw heads for, as the person sees it. Its own gesture, so the call screen's swipe down and the
    /// main picture's tap to focus never see it.
    private func insetDrag(in main: CGRect) -> some Gesture {
        DragGesture(coordinateSpace: .named(Self.space))
            .updating($isMovingInset) { _, moving, _ in moving = true }
            .onChanged { insetOffset = $0.translation }
            .onEnded { value in
                withAnimation(throwAnimation) {
                    insetCorner = CallStageLayout.corner(nearest: value.predictedEndLocation, in: main, turn: turn)
                    insetOffset = .zero
                }
            }
    }

    /// Moves every preview together, so they never cover each other, and settles them in the corner
    /// the throw heads for, or tucks them away at the side they are pushed over (`CallBubblePlacement.tuck`).
    /// `previews` is where they sit together, on screen. Takes the drag from the call screen's swipe down.
    private func drag(_ previews: CGRect?) -> some Gesture {
        DragGesture(coordinateSpace: .named(Self.space))
            .updating($isDragging) { _, moving, _ in moving = true }
            .onChanged { dragOffset = $0.translation }
            .onEnded { value in
                var thrown = CallStageLayout.corner(nearest: value.predictedEndLocation, in: frame, turn: turn)
                let edge = previews.flatMap {
                    tuckEdge(of: $0, translation: value.translation, velocity: value.velocity)
                }
                if let edge { thrown.horizontal = edge }
                withAnimation(throwAnimation) {
                    corner = thrown
                    if edge != nil { isTucked = true }
                    dragOffset = .zero
                }
            }
    }

    /// The side the previews at `previews` on screen tuck away at after a drag, as the person sees it, or nil.
    private func tuckEdge(of previews: CGRect, translation: CGSize, velocity: CGSize) -> HorizontalEdge? {
        let seen = turn.asSeen(previews, in: frame.size)
        let moved = turn.asSeen(CGPoint(x: translation.width, y: translation.height))
        let speed = turn.asSeen(CGPoint(x: velocity.width, y: velocity.height))
        let released = CGPoint(x: seen.midX + moved.x, y: seen.midY + moved.y)
        let carried = CallBubblePlacement.carried(released, velocity: CGSize(width: speed.x, height: speed.y))
        return CallBubblePlacement.tuck(
            released: released, carried: carried, bubble: seen.size, width: turn.asSeen(frame.size).width)
    }

    private func tuck() {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.callOverlay) { isTucked = true }
    }
}

/// Takes the taps on a camera's big picture while `isOn`, where a double-tap flips the person's camera. While
/// `focuses`, a tap also focuses the person's own camera where it lands and shows the ring there for a second.
private struct CallBigCameraTaps: ViewModifier {
    let engine: any CallEngineActions
    let isOn: Bool
    let focuses: Bool
    /// The tile's size, which the tap's point is in.
    let size: CGSize
    let onTap: (Bool) -> Void
    let onDoubleTap: () -> Void

    /// Each tap makes a new spot, so a tap on the same place shows the ring again.
    private struct Spot {
        let point: CGPoint
        let id = UUID()
    }

    @State private var spot: Spot?

    func body(content: Content) -> some View {
        content
            .overlay {
                if isOn, let spot {
                    CallFocusRing()
                        .position(spot.point)
                        .id(spot.id)
                        .transition(.opacity)
                }
            }
            .gesture(SpatialTapGesture().onEnded { tapped(at: $0.location) }, including: isOn ? .all : .subviews)
            .simultaneousGesture(TapGesture(count: 2).onEnded { onDoubleTap() }, including: isOn ? .all : .subviews)
            .task(id: spot?.id) {
                guard spot != nil, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                withAnimation(PaeoniaMotion.stateChange) { spot = nil }
            }
    }

    private func tapped(at point: CGPoint) {
        let focused = focuses && engine.focusCamera(at: point, in: size)
        if focused {
            spot = Spot(point: point)
        }
        onTap(focused)
    }
}

/// What VoiceOver hears of one picture: its name, what it shows while it waits for frames, and the
/// one thing a tap on it does.
private struct CallStageTileAccessibility: ViewModifier {
    let video: CallStageVideo
    let partnerName: String
    let isPrimary: Bool
    let value: Text
    let hint: Text
    let isButton: Bool
    let onActivate: () -> Void
    let onFlip: () -> Void
    /// Tucks the previews away, on a preview.
    let onHide: (() -> Void)?

    func body(content: Content) -> some View {
        content
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(video.accessibilityLabel(partnerName: partnerName, isMain: isPrimary))
            .accessibilityValue(value)
            .accessibilityAddTraits(isButton ? .isButton : [])
            .accessibilityHint(hint)
            .accessibilityAction { onActivate() }
            .accessibilityActions {
                if video.source == .local {
                    Button(action: onFlip) { Text(.callsFlipCamera) }
                }
                if let onHide {
                    Button(action: onHide) { Text(.callsHideCameras) }
                }
            }
            .accessibilityIdentifier(video.accessibilityIdentifier(isMain: isPrimary))
    }
}

/// Shows where a tap focused the person's own camera, as the Camera app does. It settles in from
/// a little larger, and `CallBigCameraTaps` fades it out after a second.
private struct CallFocusRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSettled = false

    private static let size: CGFloat = 72

    var body: some View {
        Circle()
            .strokeBorder(.white, lineWidth: 1.5)
            .frame(width: Self.size, height: Self.size)
            .scaleEffect(isSettled || reduceMotion ? 1 : 1.3)
            .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                withAnimation(PaeoniaMotion.cardReveal) { isSettled = true }
            }
    }
}

/// One video with what it says when its picture stops: blurred with a spinner while the partner's
/// catches up, or with a pause symbol while a camera, theirs or this person's own, is paused. The
/// partner's screen shows a spinner until its first picture too.
private struct CallStageTile: View {
    let engine: any CallEngineActions
    let video: CallStageVideo
    let session: CallSession
    let partnerName: String
    let partnerPhoto: UUID?

    var body: some View {
        CallStageVideoView(engine: engine, video: video)
            .overlay {
                switch video {
                case let .partner(lane):
                    CallPartnerVideoCover(session: session, lane: lane, partnerName: partnerName)
                    CallStartingCameraCover(isStarting: session.partnerPictures[lane].isStarting)
                    if !session.isPartnerCameraOn {
                        CallPartnerFaceCard(photo: partnerPhoto, name: partnerName)
                    }
                case .partnerScreen: CallPartnerScreenCover(session: session)
                case let .local(lane):
                    let isPaused = session.localCameras.sending.states[lane] == .paused
                    ZStack {
                        if isPaused { CallPausedCameraCover(text: Text(.callsYourCameraPaused)) }
                    }
                    .animation(PaeoniaMotion.standardCurve(duration: 0.3), value: isPaused)
                    CallStartingCameraCover(isStarting: session.localCameras.isStarting(lane))
                }
            }
    }
}

/// The partner's face in their tile while their camera is off and this person's own camera fills the screen
/// (`CallStageOrder.ownFillsAlone`), so a tap on it brings the call's face back.
private struct CallPartnerFaceCard: View {
    let photo: UUID?
    let name: String

    var body: some View {
        GeometryReader { proxy in
            PaeoniaCoupleAvatar(
                mediaAssetID: photo, name: name, tint: .paeoniaPartner,
                size: min(proxy.size.width, proxy.size.height) * 0.6, isCurrentUser: false)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Color.paeoniaBackgroundPrimary.mix(with: .paeoniaPartner, by: 0.2))
        .accessibilityHidden(true)
    }
}
