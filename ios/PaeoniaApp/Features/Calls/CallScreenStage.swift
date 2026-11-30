import SwiftUI

/// The call screen's videos (`CallStageView`) over the whole window, with room left for the
/// chevron's row and the controls. The previews and a fitted shared screen keep out of that room.
struct CallScreenStage: View {
    let engine: any CallEngineActions
    let session: CallSession
    let stage: CallStage
    let partnerName: String
    /// The previews and a fitted shared screen keep out of the controls' room. While the controls are
    /// hidden, the previews move into it.
    let makesRoomForControls: Bool
    /// The height of the controls' stack (`CallStageLayout.margins`).
    let controlsHeight: CGFloat
    /// The edge that is the top on a phone on its side holds something, so the previews keep out of it.
    let makesRoomForTitle: Bool
    /// The window's safe area, measured outside the stage.
    let safeArea: EdgeInsets
    let turn: CallTurn
    @Binding var corner: CallPreviewCorner
    let sharedScreen: CallSharedScreenMode
    let toggleSharedScreen: (() -> Void)?
    let bringForward: (CallVideoSource) -> Void
    let zoom: CameraZoom?
    let onPinch: (Bool) -> Void
    let onCameraTap: (CGPoint) -> Void
    /// The pill that says where the partner is, which the stage holds beside a fitted shared screen.
    let placePill: PresencePlacePill.Content?
    let openPlace: (AppPlace) -> Void

    var body: some View {
        GeometryReader { proxy in
            CallStageView(
                engine: engine, session: session, stage: stage, partnerName: partnerName,
                frame: CGRect(origin: .zero, size: proxy.size), margins: previewMargins(safeArea),
                safeArea: safeArea, turn: turn, corner: $corner, sharedScreen: sharedScreen,
                toggleSharedScreen: toggleSharedScreen, bringForward: bringForward, zoom: zoom, onPinch: onPinch,
                onCameraTap: onCameraTap, placePill: placePill, openPlace: openPlace)
        }
        .ignoresSafeArea()
    }

    /// The room the previews and a fitted shared screen leave for the chevron's row and the controls, on
    /// screen.
    private func previewMargins(_ insets: EdgeInsets) -> EdgeInsets {
        CallStageLayout.margins(
            safeArea: insets, controlsHeight: makesRoomForControls ? controlsHeight : nil,
            titleTurn: makesRoomForTitle ? turn : .none)
    }
}
