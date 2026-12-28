import Foundation

// MARK: - Taking a message back

extension ThreadChatViewModel {
    func canDelete(_ message: ThreadChatMessage) -> Bool {
        message.canDelete(by: participants.currentUserID)
    }

    /// Asks the user to confirm, since the message disappears for both of them.
    func askToDelete(_ message: ThreadChatMessage) {
        guard canDelete(message) else { return }
        if message.delivery == .sending, let operationID = message.clientOperationID,
           let owner = participants.currentUserID {
            Task {
                isCancellingSend = await service.canCancelSend(ownerUserID: owner, operationID: operationID)
                deleteTarget = message
            }
        } else {
            isCancellingSend = false
            deleteTarget = message
        }
    }

    func cancelDelete() {
        deleteTarget = nil
    }

    /// Takes back the message the user confirmed. It shows as deleted at once, also offline,
    /// and the delete waits in the send queue until the phone is online. A message that
    /// never left the phone is dropped, and the partner never sees it.
    func confirmDelete(_ target: ThreadChatMessage) async -> ThreadChatDeletionResult? {
        deleteTarget = nil
        guard let ownerUserID = participants.currentUserID else { return nil }
        // The list may have moved on while the question was open, for example the message
        // was sent or the partner's phone confirmed it.
        let message = messages.first {
            $0.id == target.id || (target.clientOperationID != nil && $0.clientOperationID == target.clientOperationID)
        } ?? target
        guard canDelete(message) else { return nil }
        let result: ThreadChatDeletionResult
        do {
            result = try await service.deleteMessage(
                ownerUserID: ownerUserID,
                message: message,
                operation: operationProvider.makeOperation()
            )
        } catch ThreadChatServiceError.stillSending {
            notice = .deleteWaiting
            return nil
        } catch {
            notice = .deleteFailed
            return nil
        }
        PaeoniaHaptics.destructiveActionConfirmed()
        await readStore(ownerUserID: ownerUserID)
        syncInBackground()
        return result
    }

    /// An attempted send may not have a server row to show the pending delete on yet.
    var hasPendingDeleteWithoutRow: Bool {
        pendingDeletions.bySendOperationID.keys.contains { operationID in
            let messageID = pendingDeletions.messageIDs[operationID]
            return !messages.contains {
                ($0.clientOperationID == operationID || $0.id == messageID) && $0.isDeleted
            }
        }
    }

    /// A reply or an edit that points at a message that was taken back, by either person,
    /// has nothing left to point at. The server refuses a reply to it.
    func dropTargetsOfDeletedMessages() {
        if case let .message(target)? = replyTarget, isDeleted(target.id) { replyTarget = nil }
        if let editing = editTarget, isDeleted(editing.id) { cancelEdit() }
    }

    private func isDeleted(_ messageID: UUID) -> Bool {
        messages.first { $0.id == messageID }?.isDeleted == true
    }
}
