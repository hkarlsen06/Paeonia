import SwiftUI

/// The videos of the call screen (`CallStage`). The big one fills the stage, or for the partner's
/// shared screen fits beside the previews until the call screen asks for it full (`CallSharedScreenMode`),
/// when only the partner's camera stays over it.
/// The others are previews in the person's corner (`CallPreviewCorner`). A tap on a preview makes it the
/// big one, and the big one takes the preview's place. A drag moves the previews together to any corner,
/// as in FaceTime, and a fitted shared screen moves to the side they leave. Each video keeps its one view
/// through every swap, so a paused partner's last frame stays on screen. The person's own preview wears
/// the flip button (`CallFlipButton`), and a pinch on their own camera zooms the back camera. A tap on
/// their own camera while it is the big video focuses it there (`CallFocusRing`). Beside a
/// fitted shared screen the pill that says where the partner is sits after the previews
/// (`CallStageLayout.holdsPill`).
struct CallStageView: View {
    let engine: any CallEngineActions
    let session: CallSession
    let stage: CallStage
    let partnerName: String
    /// Where the stage shows in the window.
    let frame: CGRect
    /// The room the previews leave at the stage's edges, on screen, such as for the controls.
    let margins: EdgeInsets
    /// The screen's own edges inside `frame`, on screen. A shared screen stays inside them.
    let safeArea: EdgeInsets
    let turn: CallTurn
    @Binding var corner: CallPreviewCorner
    let sharedScreen: CallSharedScreenMode
    /// Fills the display with the big shared screen, or fits it back beside the previews. VoiceOver and
    /// Switch Control reach it on that tile. Nil while the controls can't hide, such as while the call
    /// reconnects.
    let toggleSharedScreen: (() -> Void)?
    let bringForward: (CallVideoSource) -> Void
    /// The back camera's zoom while it sends. Nil while a pinch can't zoom.
    let zoom: CameraZoom?
    /// A pinch on the person's own camera started (true) or ended (false).
    let onPinch: (Bool) -> Void
    /// A tap on the person's own camera while it is the big video, where it landed on the video.
    let onCameraTap: (CGPoint) -> Void
    let placePill: PresencePlacePill.Content?
    let openPlace: (AppPlace) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var dragOffset = CGSize.zero
    @State private var pillSize = CGSize.zero
    /// The zoom when the pinch began, while one runs. A gesture state, so a pinch that is cancelled
    /// also lets go.
    @GestureState private var pinchStart: Double?

    static let space = "callStage"

    var body: some View {
        let holdsPill = placePill != nil && CallStageLayout.holdsPill(stage, sharedScreen: sharedScreen, turn: turn)
        let layout = CallStageLayout(
            stage: stage, session: session, in: frame, margins: margins, safeArea: safeArea, corner: corner,
            turn: turn, sharedScreen: sharedScreen, pill: holdsPill ? pillSize : nil)
        // A hidden preview keeps a place, because each video keeps its one view.
        let isOverScreen = stage.main == .partnerScreen
        ZStack {
            ForEach(stage.sources, id: \.self) { source in
                if let tile = layout.tiles[source] {
                    let isMain = source == stage.main
                    let isHidden = !isMain && isOverScreen && sharedScreen.hides(source)
                    self.tile(source, at: tile, isMain: isMain, isHidden: isHidden)
                }
            }
            if let placePill, let slot = layout.pill {
                // Measured inside the width it gets, so a wrapped pill reports all its lines.
                CallPlacePill(content: placePill, open: openPlace, wraps: true)
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { pillSize = $0 }
                    .frame(maxWidth: slot.maxWidth)
                    .position(slot.center)
                    .zIndex(2)
                    .transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .coordinateSpace(.named(Self.space))
        .onChange(of: pinchStart != nil) { _, isPinching in onPinch(isPinching) }
    }

    /// One structure for the big video and a preview, so a swap moves the same view instead of
    /// building a new one.
    private func tile(
        _ source: CallVideoSource, at tile: CallStageLayout.Tile, isMain: Bool, isHidden: Bool
    ) -> some View {
        let offset = isMain ? .zero : dragOffset
        let swaps = isMain ? GestureMask.none : .all
        let toggles = isMain && source == .partnerScreen ? toggleSharedScreen : nil
        // A preview, and the big shared screen while it can toggle, get the button trait below. The
        // big video takes no tap of its own.
        let pinches = source == .local && zoom != nil
        // swiftlint:disable:next accessibility_trait_for_button
        return CallStageTile(engine: engine, source: source, session: session, partnerName: partnerName)
            .overlay(alignment: .bottomTrailing) {
                if source == .local, !isMain {
                    CallFlipButton { engine.flipCamera() }
                        .transition(.opacity)
                }
            }
            // The video view takes no touches, so the tile needs a shape of its own.
            .contentShape(.rect)
            .modifier(CallCameraFocus(
                engine: engine, isOn: isMain && source == .local, size: tile.size, onTap: onCameraTap))
            // The big video leaves its taps to the call screen, which hides and shows the controls.
            // The person's own camera focuses first (`CallCameraFocus`).
            .gesture(TapGesture().onEnded { bringForward(source) }, including: swaps)
            .gesture(drag, including: swaps)
            // Before the drag and the call screen's swipe down, which see only one finger.
            .highPriorityGesture(pinch, including: pinches ? .all : .subviews)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(source.accessibilityLabel(partnerName: partnerName))
            .accessibilityValue(accessibilityValue(of: source))
            .accessibilityAddTraits(isMain && toggles == nil ? [] : .isButton)
            .accessibilityHint(accessibilityHint(isMain: isMain, toggles: toggles != nil))
            .accessibilityAction {
                if isMain { toggles?() } else { bringForward(source) }
            }
            .accessibilityActions {
                if source == .local {
                    Button { engine.flipCamera() } label: { Text(.callsFlipCamera) }
                }
            }
            .accessibilityIdentifier(source.accessibilityIdentifier)
            .modifier(CallTilePlacement(
                center: CGPoint(x: tile.center.x + offset.width, y: tile.center.y + offset.height),
                size: tile.size, degrees: turn.angle.degrees,
                cornerRadius: source.cornerRadius(isMain: isMain, width: tile.size.width), isOutlined: !isMain))
            .opacity(isHidden ? 0 : 1)
            .allowsHitTesting(!isHidden)
            .accessibilityHidden(isHidden)
            .zIndex(isMain ? 0 : 1)
            // A scale here would grow the whole stage around its middle, so a tile only fades.
            .transition(.opacity)
    }

    private func accessibilityHint(isMain: Bool, toggles: Bool) -> Text {
        if !isMain { return Text(.callsPreviewHint) }
        guard toggles else { return Text(verbatim: "") }
        return switch sharedScreen {
        case .fitted: Text(.callsPartnerScreenFillHint)
        case .full: Text(.callsPartnerScreenShowButtonsHint)
        }
    }

    /// What VoiceOver says about the partner's video or screen while it waits for frames.
    private func accessibilityValue(of source: CallVideoSource) -> Text {
        switch source {
        case .partner: CallPartnerVideoCover.accessibilityValue(of: session, partnerName: partnerName)
        case .partnerScreen: CallPartnerScreenCover.accessibilityValue(of: session, partnerName: partnerName)
        case .local: Text(verbatim: "")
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

    /// Moves every preview together, so they never cover each other, and settles them in the corner
    /// the throw heads for. Takes the drag from the call screen's swipe down.
    private var drag: some Gesture {
        DragGesture(coordinateSpace: .named(Self.space))
            .onChanged { dragOffset = $0.translation }
            .onEnded { value in
                withAnimation(reduceMotion ? nil : .spring(duration: 0.35, bounce: 0.15)) {
                    corner = CallStageLayout.corner(nearest: value.predictedEndLocation, in: frame, turn: turn)
                    dragOffset = .zero
                }
            }
    }
}

/// Focuses the person's own camera where a tap lands while `isOn`, and shows the ring there for a
/// second.
private struct CallCameraFocus: ViewModifier {
    let engine: any CallEngineActions
    let isOn: Bool
    /// The tile's size, which the tap's point is in.
    let size: CGSize
    let onTap: (CGPoint) -> Void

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
            .task(id: spot?.id) {
                guard spot != nil, (try? await Task.sleep(for: .seconds(1))) != nil else { return }
                withAnimation(PaeoniaMotion.stateChange) { spot = nil }
            }
    }

    private func tapped(at point: CGPoint) {
        if engine.focusCamera(at: point, in: size) {
            spot = Spot(point: point)
        }
        onTap(point)
    }
}

/// Shows where a tap focused the person's own camera, as the Camera app does. It settles in from
/// a little larger, and `CallCameraFocus` fades it out after a second.
private struct CallFocusRing: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isSettled = false

    private static let size: CGFloat = 72

    var body: some View {
        Circle()
            .strokeBorder(.white, lineWidth: 1.5)
            .frame(width: Self.size, height: Self.size)
            .scaleEffect(isSettled || reduceMotion ? 1 : 1.3)
            .shadow(color: .black.opacity(0.3), radius: 4)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .onAppear {
                withAnimation(PaeoniaMotion.cardReveal) { isSettled = true }
            }
    }
}

/// One video with what it says when the partner's picture stops: blurred with a spinner while it
/// catches up, or with a pause symbol while their camera is paused. The partner's screen shows a
/// spinner until its first picture too.
private struct CallStageTile: View {
    let engine: any CallEngineActions
    let source: CallVideoSource
    let session: CallSession
    let partnerName: String

    var body: some View {
        CallVideoView(engine: engine, source: source)
            .overlay {
                switch source {
                case .partner: CallPartnerVideoCover(session: session, partnerName: partnerName)
                case .partnerScreen: CallPartnerScreenCover(session: session)
                case .local: EmptyView()
                }
            }
    }
}

/// Covers the partner's last frame while their video has stopped, so it never stands still as if
/// they had frozen. A paused camera says so, and a stall shows a spinner until frames come again.
struct CallPartnerVideoCover: View {
    let session: CallSession
    let partnerName: String

    var body: some View {
        ZStack {
            if session.partnerMainCamera == .paused {
                cover {
                    VStack(spacing: PaeoniaSpacing.space8) {
                        Image(systemName: "pause.fill")
                            .font(.system(size: 22, weight: .semibold))
                            .accessibilityHidden(true)
                        Text(.callsPartnerCameraPaused(partnerName))
                            .font(PaeoniaTypography.caption)
                            .multilineTextAlignment(.center)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(.white)
                    .padding(PaeoniaSpacing.space8)
                }
            } else if session.partnerMainPicture.isStalled, session.partnerMainCamera == .on {
                cover { ProgressView().tint(.white) }
            }
        }
        .animation(PaeoniaMotion.standardCurve(duration: 0.3), value: session.partnerMainCamera)
        .animation(PaeoniaMotion.standardCurve(duration: 0.3), value: session.partnerMainPicture.isStalled)
    }

    /// What VoiceOver says about the partner's video while it has stopped.
    static func accessibilityValue(of session: CallSession, partnerName: String) -> Text {
        if session.partnerMainCamera == .paused { return Text(.callsPartnerCameraPaused(partnerName)) }
        if session.partnerMainPicture.isStalled { return Text(.callsPartnerVideoStalled(partnerName)) }
        return Text(verbatim: "")
    }

    /// The material blurs the video under it, which is a UIKit view that a SwiftUI blur can't reach.
    private func cover(@ViewBuilder _ content: () -> some View) -> some View {
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay { content() }
            .transition(.opacity)
    }
}

/// Covers the partner's shared screen with a spinner until its first picture arrives, because it
/// shows as soon as the partner starts, and blurs its last picture while new ones are late, so it
/// never stands still as if their screen had frozen.
struct CallPartnerScreenCover: View {
    let session: CallSession

    /// No picture has come yet, or none has come for a moment.
    static func isWaiting(_ session: CallSession) -> Bool {
        session.partnerScreenAspectRatio == nil || session.isPartnerScreenStalled
    }

    static func accessibilityValue(of session: CallSession, partnerName: String) -> Text {
        isWaiting(session) ? Text(.callsPartnerScreenWaiting(partnerName)) : Text(verbatim: "")
    }

    var body: some View {
        ZStack {
            if Self.isWaiting(session) {
                // The material blurs the video under it, which is a UIKit view that a SwiftUI blur
                // can't reach. Before the first picture the video is black, so it shows as a dim tile.
                Rectangle()
                    .fill(.ultraThinMaterial)
                    .overlay { ProgressView().tint(.white) }
                    .transition(.opacity)
            }
        }
        .animation(PaeoniaMotion.standardCurve(duration: 0.3), value: Self.isWaiting(session))
    }
}

/// Switches between the front and the back camera. It sits on the person's own preview, where
/// FaceTime has it, and turns with the preview.
struct CallFlipButton: View {
    let flip: () -> Void

    private static let size: CGFloat = 32

    var body: some View {
        Button(action: flip) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: Self.size, height: Self.size)
                .glassEffect(.regular.interactive(), in: Circle())
                // A larger target than the circle, inside the preview's corner.
                .padding(PaeoniaSpacing.space4)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(.callsFlipCamera))
        .accessibilityIdentifier("calls.flip")
    }
}
