import SwiftUI

struct WidgetDrawingActions: View {
    let viewModel: WidgetDrawingViewModel
    @Binding var sendButtonFrame: CGRect
    let send: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.screenWave) private var screenWave

    private enum SendLabel { case send, sending, sent }

    // A new edit can replace the drawing that is still uploading. The wave snapshots
    // the label when the send starts, so it needs the checkmark immediately.
    private var label: SendLabel {
        if viewModel.canSave { return .send }
        switch viewModel.delivery {
        case .sending: return screenWave.isAvailable ? .sent : .sending
        case .sent: return .sent
        case .waiting, .idle: return .send
        }
    }

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        let label = self.label
        let snapshotting = viewModel.delivery == .sending && label == .sent
        layout {
            Button {
                // Undo takes a clear back.
                viewModel.clearCanvas()
                PaeoniaHaptics.destructiveActionConfirmed()
            } label: {
                Text(.widgetDrawingClearButton)
            }
            .buttonStyle(PaeoniaSecondaryButtonStyle())
            .disabled(!viewModel.canClear)

            Button(action: send) {
                if label == .sent {
                    Label {
                        Text(.widgetDrawingSaved)
                    } icon: {
                        Image(systemName: "checkmark").accessibilityHidden(true)
                    }
                } else {
                    Text(.widgetDrawingSaveButton)
                        .accessibilityLabel(Text(.widgetDrawingSaving), isEnabled: label == .sending)
                }
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: label == .sending, isComplete: label == .sent))
            .disabled(!viewModel.canSave)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { sendButtonFrame = $0 }
            .accessibilityIdentifier("widgetDrawing.send")
            .animation(snapshotting ? nil : PaeoniaMotion.stateChange, value: label)
        }
    }
}
