import Foundation

// MARK: - View-once photos and videos

extension ThreadChatViewModel {
    /// Queues one photo or video from the camera that the partner can open once.
    /// `failedOperationID` is the failed copy that the person tapped to send again.
    func sendViewOnce(
        _ attachment: ThreadChatAttachment, replacingFailed failedOperationID: UUID? = nil
    ) async -> Bool {
        guard let ownerUserID = participants.currentUserID, isChatAvailable else {
            notice = .unavailable
            return false
        }
        guard !isQueueing, !PhotoDescription.isTooLong(attachment.accessibilityText),
              let attachments = attachmentsPayload(for: [attachment])
        else { return false }
        isQueueing = true
        defer { isQueueing = false }

        do {
            try await queue(ownerUserID: ownerUserID, replacingFailed: failedOperationID) { createThread in
                _ = try await service.queueViewOnceMessage(
                    ownerUserID: ownerUserID,
                    coupleID: coupleID,
                    subject: subject,
                    threadID: threadID,
                    attachments: attachments,
                    createThread: createThread,
                    operation: operationProvider.makeOperation()
                )
            }
            return true
        } catch {
            notice = .attachmentsFailed
            return false
        }
    }

    /// Sends a failed view-once message again from the copy kept on this phone.
    func resendViewOnce(_ message: ThreadChatMessage) async {
        guard message.delivery == .failed, let attachment = message.attachments?.first(where: { $0.local != nil })
        else { return }
        _ = await sendViewOnce(attachment, replacingFailed: message.clientOperationID)
    }

    /// The partner's unopened message can be opened, either partner's can be kept while the
    /// server allows it, and the partner notes a screenshot while it is open.
    func canAct(_ action: ThreadChatViewOnceAction, on message: ThreadChatMessage) -> Bool {
        guard message.delivery == .sent, !message.isDeleted, let viewOnce = message.viewOnce else { return false }
        let isOwn = message.senderUserID == participants.currentUserID
        switch action {
        case .open: return !isOwn && viewOnce == .unopened
        case .save: return message.savedByUserID == nil && (isOwn ? viewOnce == .unopened : viewOnce != .expired)
        case .screenshot: return !isOwn && viewOnce != .expired && message.screenshotAt == nil
        }
    }

    /// Keeps the message or notes a screenshot. Returns whether that was saved to send.
    @discardableResult
    func act(_ action: ThreadChatViewOnceAction, on message: ThreadChatMessage) async -> Bool {
        guard let ownerUserID = participants.currentUserID, canAct(action, on: message) else { return false }
        do {
            try await service.actOnViewOnce(
                ownerUserID: ownerUserID, message: message, action: action, operation: operationProvider.makeOperation()
            )
        } catch {
            notice = .viewOnceFailed
            return false
        }
        // The service posted the change, and the live updates read it.
        syncInBackground()
        return true
    }

    /// Opens the partner's message for good. `show` runs once that is saved on this phone, and returns
    /// whether the person could see the picture. If not, the open is taken back before it is sent.
    func openViewOnce(_ message: ThreadChatMessage, show: () -> Bool) async -> ThreadChatViewOnceOpening {
        guard let ownerUserID = participants.currentUserID, canAct(.open, on: message) else { return .failed }
        let operation = operationProvider.makeOperation()
        do {
            try await service.actOnViewOnce(
                ownerUserID: ownerUserID, message: message, action: .open, operation: operation
            )
        } catch {
            notice = .viewOnceFailed
            return .failed
        }
        // The send starts only after this, so an open that is taken back is still on this phone.
        let isShown = show()
        if !isShown, await service.takeBackViewOnceOpen(
            ownerUserID: ownerUserID, message: message, operationID: operation.id
        ) {
            return .takenBack
        }
        syncInBackground()
        return isShown ? .shown : .sentUnseen
    }

    func showViewOnceGone() {
        notice = .viewOnceGone
    }
}
