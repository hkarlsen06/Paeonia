import SwiftUI

struct WidgetDrawingActions: View {
    let viewModel: WidgetDrawingViewModel
    @Binding var sendButtonFrame: CGRect
    let purpose: FirstDrawingPurpose?
    let send: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var actionTitle: LocalizedStringResource {
        switch purpose {
        case .waitsForPartner: .widgetDrawingInviteSave
        case .drawsBack: .widgetDrawingReply
        case nil: .widgetDrawingSaveButton
        }
    }

    private var savesLocally: Bool {
        if case .waitsForPartner = purpose { return true }
        return false
    }

    var body: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: PaeoniaSpacing.space8) {
                sendButton
                clearButton
            }
        } else {
            // Clear keeps its own width, so a long send label stays on one line.
            HStack(spacing: PaeoniaSpacing.space8) {
                clearButton.fixedSize(horizontal: true, vertical: false)
                sendButton
            }
        }
    }

    private var clearButton: some View {
        Button {
            viewModel.clearCanvas()
            PaeoniaHaptics.destructiveActionConfirmed()
        } label: {
            Text(.widgetDrawingClearButton)
        }
        .buttonStyle(PaeoniaSecondaryButtonStyle())
        .disabled(!viewModel.canClear)
    }

    private var sendButton: some View {
        // The wave snapshots this button as soon as a save starts. Only a
        // completed operation can put a checkmark in that snapshot.
        let confirmed = viewModel.delivery == .sent && !viewModel.canSave
        return Button(action: send) {
            if confirmed {
                Label {
                    Text(savesLocally ? .widgetDrawingInviteSaved : .widgetDrawingSaved)
                } icon: {
                    Image(systemName: "checkmark").accessibilityHidden(true)
                }
            } else {
                Text(actionTitle)
                    .accessibilityLabel(
                        Text(savesLocally ? .widgetDrawingInviteSaving : .widgetDrawingSaving),
                        isEnabled: viewModel.isPublishing
                    )
            }
        }
        .buttonStyle(PaeoniaPrimaryButtonStyle(isLoading: viewModel.isPublishing, isComplete: confirmed))
        .disabled(!viewModel.canSave)
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { sendButtonFrame = $0 }
        .accessibilityIdentifier("widgetDrawing.send")
        .animation(PaeoniaMotion.stateChange, value: confirmed)
    }
}
