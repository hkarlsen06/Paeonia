import SwiftUI

/// The call screen's videos (`CallStageView`) over the whole window, with room left for the
/// chevron's row and the controls. The previews and a fitted shared screen keep out of that room.
/// It draws the stage `order` gives, except while a video's cameras spin (`CallStageSpin`).
struct CallScreenStage: View {
    let engine: any CallEngineActions
    let session: CallSession
    let order: CallStageOrder
    let partnerName: String
    /// The previews and a fitted shared screen keep out of the controls' room. While the controls are
    /// hidden, the previews fall to the corners (`CallHiddenCorners`).
    let makesRoomForControls: Bool
    /// The height of the controls' stack (`CallStageLayout.margins`).
    let controlsHeight: CGFloat
    /// The edge that is the top on a phone on its side holds the top bar, so the previews keep out of it.
    let makesRoomForTitle: Bool
    /// The edge that is the bottom on a phone on its side holds the person's camera row.
    let makesRoomForRow: Bool
    /// What stays while the controls hide, so the previews keep out of its way.
    let kept: CallKept
    /// The window's safe area, measured outside the stage.
    let safeArea: EdgeInsets
    let turn: CallTurn
    @Binding var corner: CallPreviewCorner
    let sharedScreen: CallSharedScreenMode
    let toggleSharedScreen: (() -> Void)?
    let bringForward: (CallVideoSource) -> Void
    let zoom: CameraZoom?
    let onPinch: (Bool) -> Void
    let onCameraTap: (CGPoint, Bool) -> Void
    /// Runs a change of the stage with a fade out and in, as `CallScreen` does under Reduce Motion.
    let fade: (@escaping () -> Void) -> Void
    /// The pill that says where the partner is, which the stage holds beside a fitted shared screen.
    let placePill: PresencePlacePill.Content?
    let openPlace: (AppPlace) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = CallStageSpin()

    var body: some View {
        let shown = spin.shown(session, reducesMotion: reduceMotion)
        GeometryReader { proxy in
            CallStageView(
                engine: engine, session: shown, stage: order.stage(for: shown), partnerName: partnerName,
                frame: CGRect(origin: .zero, size: proxy.size), margins: previewMargins(safeArea, screen: proxy.size),
                safeArea: safeArea, kept: makesRoomForControls ? nil : kept, turn: turn, corner: $corner,
                sharedScreen: sharedScreen,
                toggleSharedScreen: toggleSharedScreen, bringForward: bringForward, zoom: zoom, onPinch: onPinch,
                onCameraTap: onCameraTap, spinDegrees: spin.degrees, turning: spin.turning, holds: spin.holds,
                placePill: placePill, openPlace: openPlace)
            // The whole display as the person sees it is what two pictures share, next to the main picture of
            // whichever phone sends both.
            .onChange(
                of: CallTileArrangement.stripShape(onScreen: turn.asSeen(proxy.size), mainRatio: session.bothMainRatio),
                initial: true
            ) { _, shape in
                engine.setStripShape(shape)
            }
        }
        .ignoresSafeArea()
        .onChange(of: CallStageCameras(session), initial: true) {
            spin.follow(session, reducesMotion: reduceMotion, fade: fade, reached: engine.partnerCamerasDrawn)
        }
        .onChange(of: reduceMotion) {
            spin.follow(session, reducesMotion: reduceMotion, fade: fade, reached: engine.partnerCamerasDrawn)
        }
        .onDisappear { spin.stop() }
    }

    /// The room the previews and a fitted shared screen leave for the chevron's row and the controls, on
    /// screen.
    private func previewMargins(_ insets: EdgeInsets, screen: CGSize) -> EdgeInsets {
        guard makesRoomForControls else {
            return CallHiddenCorners.margins(
                safeArea: insets, turn: turn, corner: corner, kept: kept, screen: screen)
        }
        return CallStageLayout.margins(
            safeArea: insets, controlsHeight: controlsHeight,
            titleTurn: makesRoomForTitle ? turn : .none, rowTurn: makesRoomForRow ? turn : .none)
    }
}
