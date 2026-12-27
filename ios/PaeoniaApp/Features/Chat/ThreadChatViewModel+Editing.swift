import Foundation

// MARK: - Editing

extension ThreadChatViewModel {
    struct MessageEdit {
        let target: ThreadChatMessage
        let identity: EncryptionIdentity?
        private(set) var attempt: EditThreadMessageRequest?

        mutating func request(for body: String) -> EditThreadMessageRequest {
            if let attempt, attempt.body.utf8.elementsEqual(body.utf8) { return attempt }
            let request = EditThreadMessageRequest(
                messageID: target.id, body: body, expectedRevision: target.revisionForEditing, identity: identity
            )
            attempt = request
            return request
        }
    }

    var editTarget: ThreadChatMessage? { edit?.target }

    /// How saving an edit went, so the composer knows what to do with its text.
    enum EditOutcome {
        /// Saved, or nothing changed. The composer puts back what it held before.
        case saved
        /// Not saved. The composer stays in edit mode with the text.
        case failed
        /// Too late to edit. The composer offers to copy the correction separately.
        case windowClosed
    }

    func canEdit(_ message: ThreadChatMessage) -> Bool {
        message.canEdit(by: participants.currentUserID)
    }

    /// One edit at a time. Switching would throw away the changes typed so far.
    func startEditing(_ message: ThreadChatMessage) {
        guard canEdit(message), editTarget == nil else { return }
        let identity = service.editIdentity
        if let identity, identity.userID != message.senderUserID || identity.coupleID != coupleID {
            notice = .unavailable
            return
        }
        replyTarget = nil
        edit = MessageEdit(target: message, identity: identity)
        composerFocusRequest += 1
        Task { await presence.stopTyping() }
    }

    func cancelEdit() {
        edit = nil
    }

    /// The person may have cancelled and started another edit while the reply was on its way.
    private func finishEdit(_ request: EditThreadMessageRequest) {
        if edit?.attempt?.bodyRevision == request.bodyRevision { cancelEdit() }
    }

    /// Saves the new text of `editTarget`. The live message query shows the change on
    /// both phones once the server has it.
    func saveEdit(_ text: String) async -> EditOutcome {
        guard let target = editTarget else { return .saved }
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return .failed }
        guard body.unicodeScalars.count <= Self.maximumMessageLength else {
            notice = .messageTooLong
            return .failed
        }
        guard body != target.body else {
            cancelEdit()
            return .saved
        }
        guard let request = edit?.request(for: body) else { return .saved }
        do {
            try await service.editMessage(request)
            finishEdit(request)
            PaeoniaHaptics.selection()
            return .saved
        } catch is ThreadChatEditWindowClosedError {
            finishEdit(request)
            notice = .editWindowClosed
            return .windowClosed
        } catch {
            notice = .editFailed(PaeoniaFailure(error))
            return .failed
        }
    }
}
