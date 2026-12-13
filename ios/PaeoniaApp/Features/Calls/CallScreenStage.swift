import SwiftUI

/// The call screen's videos (`CallStageView`) over the whole window, clear of the controls over them
/// (`CallOverlayChrome`). It draws the stage `order` gives, except while Reduce Motion fades it (`CallStageFade`).
struct CallScreenStage: View {
    let engine: any CallEngineActions
    let session: CallSession
    let order: CallStageOrder
    let partnerName: String
    let partnerPhoto: UUID?
    let chrome: CallOverlayChrome
    let turn: CallTurn
    @Binding var corner: CallPreviewCorner
    @Binding var isTucked: Bool
    let sharedScreen: CallSharedScreenMode
    let toggleSharedScreen: (() -> Void)?
    let bringForward: (CallVideoSource) -> Void
    let zoom: CameraZoom?
    let onPinch: (Bool) -> Void
    let onCameraTap: (Bool) -> Void
    let onCameraDoubleTap: () -> Void
    let toggleFrontCamera: () -> Void
    /// Runs a change of the stage with a fade out and in, as `CallScreen` does under Reduce Motion.
    let fade: (@escaping () -> Void) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stageFade = CallStageFade()

    /// How long the screen's shapes hold before the partner hears them.
    private static let shapesSettle = Duration.milliseconds(300)

    var body: some View {
        let shown = stageFade.shown(session, reducesMotion: reduceMotion)
        GeometryReader { proxy in
            let seen = turn.asSeen(proxy.size)
            let shapes = CallScreenShapes(
                strip: CallTileArrangement.stripShape(
                    onScreen: seen, mainRatio: session.bothMainRatio, anyShape: session.stripTakesAnyShape),
                screen: seen.height > 0 ? seen.width / seen.height : nil)
            CallStageView(
                engine: engine, session: shown, stage: order.stage(for: shown), partnerName: partnerName,
                partnerPhoto: partnerPhoto,
                frame: CGRect(origin: .zero, size: proxy.size), chrome: chrome, turn: turn, corner: $corner,
                isTucked: $isTucked, sharedScreen: sharedScreen,
                toggleSharedScreen: toggleSharedScreen, bringForward: bringForward, zoom: zoom, onPinch: onPinch,
                onCameraTap: onCameraTap, onCameraDoubleTap: onCameraDoubleTap, toggleFrontCamera: toggleFrontCamera)
            // The whole display as the person sees it is what two pictures share, next to the main picture of
            // whichever phone sends both, and the whole display is what the partner's lone camera fills. Only
            // shapes that hold are sent: on a phone sending both on its side, passing layouts sent 0.82, 0.65 and
            // 0.82 again within 50 ms, and each restyled the partner's stage and restarted the crop.
            .task(id: shapes) {
                guard (try? await Task.sleep(for: Self.shapesSettle)) != nil else { return }
                engine.setScreenShapes(shapes)
            }
        }
        .ignoresSafeArea()
        .onChange(of: CallStageCameras(session), initial: true) {
            stageFade.follow(session, reducesMotion: reduceMotion, fade: fade)
        }
        .onDisappear { stageFade.stop() }
    }
}
