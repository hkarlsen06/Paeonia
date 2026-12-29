import SwiftUI

extension ThreadChatComposer {
    func restoreAttachmentDraft() {
        guard let editing = beginAttachmentDraft() else { return }
        if staging.staged.isEmpty, let draft = editing.draft {
            staging.restore(draft)
            if editingMessage == nil, text.wrappedValue.isEmpty {
                restore(draft.caption)
            }
        }
        // Capture the view model callback, rather than this view and its staging object.
        let saveDraft = editing.save
        staging.onDraftChange = { draft in _ = saveDraft(draft) }
        // Saving also forgets a video whose file is gone, so its notice shows once.
        if !staging.staged.isEmpty || !text.wrappedValue.isEmpty || editing.draft?.lostMedia == true {
            saveAttachmentDraftCaption(immediately: true)
        }
    }

    /// Puts text in the field that nobody typed now.
    func restore(_ newText: String) {
        guard newText != text.wrappedValue else { return }
        restoredText = newText
        text.wrappedValue = newText
    }

    func saveAttachmentDraftCaption(immediately: Bool = false) {
        guard editingMessage == nil else { return }
        staging.updateCaption(text.wrappedValue, immediately: immediately)
    }
}

/// Owns `draftText` so typing a keystroke does not invalidate `ThreadChatView.body` or re-diff
/// the message list.
struct ThreadChatComposerHost: View {
    let viewModel: ThreadChatViewModel
    let replyPreview: ThreadChatReplyPreview?
    let onSendText: (String) async -> Bool
    let onSendAttachments: (String, [ThreadChatAttachment]) async -> Bool
    let onSendVoice: (URL, Int, String?) async -> Bool
    let onPickingPicture: (Bool) -> Void
    let onOpenCamera: ((ThreadChatCameraMode) -> Void)?

    @State private var draftText = ""

    var body: some View {
        ThreadChatComposer(
            text: $draftText,
            hasPendingDelete: viewModel.hasPendingDeleteWithoutRow,
            replyPreview: replyPreview,
            editingMessage: viewModel.editTarget,
            focusRequest: viewModel.composerFocusRequest,
            onCancelReply: viewModel.cancelReply,
            onCancelEdit: viewModel.cancelEdit,
            onSaveEdit: { await viewModel.saveEdit($0) },
            onSendText: onSendText,
            onSendAttachments: onSendAttachments,
            onSendVoice: onSendVoice,
            beginVoiceDraft: { viewModel.beginVoiceDraftEditing() },
            beginAttachmentDraft: { viewModel.beginAttachmentDraftEditing() },
            onTextChanged: viewModel.draftChanged,
            onPickingPicture: onPickingPicture,
            onOpenCamera: onOpenCamera
        )
        .chatDraftFromSiri(viewModel: viewModel, text: $draftText)
    }
}
