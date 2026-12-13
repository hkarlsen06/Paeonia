import SwiftUI

/// No change to the saved draft until the person picks and confirms a recovery action.
struct UnreadableMemoryDraft: View {
    let retry: () -> Void
    let recover: (() -> Void)?
    let delete: () -> Void

    @State private var confirmsRecovery = false
    @State private var confirmsDeletion = false

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
            Text(recover == nil ? .memoriesDraftLoadFailed : .memoriesDraftPartial)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
            Button(.commonTryAgain, action: retry)
                .buttonStyle(PaeoniaPrimaryButtonStyle())
            if let recover {
                Button(.memoriesDraftRecover) { confirmsRecovery = true }
                    .buttonStyle(PaeoniaSecondaryButtonStyle())
                    .alert(Text(.memoriesDraftRecoverTitle), isPresented: $confirmsRecovery) {
                        Button(.commonCancel, role: .cancel) {}
                        Button(.memoriesDraftRecover, role: .destructive, action: recover)
                    } message: {
                        Text(.memoriesDraftRecoverMessage)
                    }
            }
            Button(.memoriesEditorDraftCancelDelete, role: .destructive) { confirmsDeletion = true }
                .frame(maxWidth: .infinity, minHeight: PaeoniaSpacing.compactButtonHeight)
                .alert(Text(.memoriesDraftDeleteTitle), isPresented: $confirmsDeletion) {
                    Button(.commonCancel, role: .cancel) {}
                    Button(.memoriesEditorDraftCancelDelete, role: .destructive, action: delete)
                } message: {
                    Text(.memoriesDraftDeleteMessage)
                }
        }
    }
}
