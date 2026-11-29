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
    /// From the bottom of the safe area to the top of the controls' stack.
    let controlsHeight: CGFloat
    /// The window's safe area, measured outside the stage.
    let safeArea: EdgeInsets
    let turn: CallTurn
    @Binding var corner: CallPreviewCorner
    let sharedScreen: CallSharedScreenMode
    let toggleSharedScreen: (() -> Void)?
    let bringForward: (CallVideoSource) -> Void
    let zoom: CameraZoom?
    let onPinch: (Bool) -> Void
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
                placePill: placePill, openPlace: openPlace)
        }
        .ignoresSafeArea()
    }

    /// The room the previews and a fitted shared screen leave for the chevron's row and the controls, on
    /// screen.
    private func previewMargins(_ insets: EdgeInsets) -> EdgeInsets {
        let roomy = makesRoomForControls
        let controls = controlsHeight + PaeoniaSpacing.space24
        let topBar = PaeoniaSpacing.compactButtonHeight + PaeoniaSpacing.space16
        return EdgeInsets(
            top: insets.top + (roomy ? topBar : PaeoniaSpacing.space8),
            leading: insets.leading + PaeoniaSpacing.screenHorizontalPadding,
            bottom: insets.bottom + (roomy ? controls + PaeoniaSpacing.space16 : PaeoniaSpacing.space24),
            trailing: insets.trailing + PaeoniaSpacing.screenHorizontalPadding
        )
    }
}
