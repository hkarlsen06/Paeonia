import Foundation

nonisolated enum ThreadChatDeletionResult: Equatable {
    case cancelledBeforeSending
    case removedFailedCopy
    case awaitingConfirmation
}

// Taking back a message. A message the server has is shown as deleted at once, and the
// delete waits in the send queue like a send does. A message that was never tried is pulled
// out of the queue, so it never reaches the partner. A message that was tried may already be
// on the server, or on its way there. It is never sent again (`withdraw`), and its delete waits
// in the queue until that has ended.
extension ThreadChatService {
    /// This only chooses the action label. The send may start while the alert is open.
    func canCancelSend(ownerUserID: UUID, operationID: UUID) async -> Bool {
        guard let operation = try? await waitingOperation(operationID, ownerUserID: ownerUserID)
        else { return false }
        return operation.status.canStart && !operation.hasBeenAttempted
    }

    @discardableResult
    func deleteMessage(
        ownerUserID: UUID,
        message: ThreadChatMessage,
        operation: SyncClientOperation
    ) async throws -> ThreadChatDeletionResult {
        let result: ThreadChatDeletionResult
        if message.isUnsent {
            result = try await dropUnsentMessage(message, ownerUserID: ownerUserID, operation: operation)
        } else {
            try await queueDeletion(of: message, ownerUserID: ownerUserID, operation: operation)
            result = .awaitingConfirmation
        }
        LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
        return result
    }

    func pendingDeletions(ownerUserID: UUID, subjectID: UUID? = nil) async -> ThreadChatPendingDeletions {
        await pendingOperationStore.chatDeletions(ownerUserID: ownerUserID, subjectID: subjectID)
    }

    /// The partner took a message back, and this phone heard it in a silent push. The cached
    /// chat shows it as deleted and loses its files, so an old message deleted while the
    /// chat is closed does not stay in the history this phone keeps.
    func applyRemoteDeletion(ownerUserID: UUID, messageID: UUID) async {
        let mediaAssetIDs = await cache.markDeletedInAnyChat(
            ownerUserID: ownerUserID,
            messageID: messageID,
            at: Date()
        )
        if !mediaAssetIDs.isEmpty { await mediaCache?.evict(mediaAssetIDs: mediaAssetIDs) }
        LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
    }

    /// A server result with the user's pending deletes and view-once actions applied. The
    /// attachments and voice recordings of every message it shows as deleted leave this phone,
    /// whoever deleted them, so a deleted file does not stay in the cache on the partner's phone.
    /// So do the files of a view-once message that was opened or expired.
    func withDeletions(
        _ incoming: [ThreadChatMessage],
        cached: [ThreadChatMessage],
        ownerUserID: UUID
    ) async -> [ThreadChatMessage] {
        let shown = ThreadChatMessage.applyingDeletions(
            incoming,
            deletions: await pendingDeletions(ownerUserID: ownerUserID)
        )
        let removed = ThreadChatMessage.mediaAssetIDsDeleted(in: shown, comparedTo: cached)
        if !removed.isEmpty { await mediaCache?.evict(mediaAssetIDs: removed) }
        return await withViewOnceActions(shown, cached: cached, ownerUserID: ownerUserID)
    }

    private func queueDeletion(
        of message: ThreadChatMessage,
        ownerUserID: UUID,
        operation: SyncClientOperation
    ) async throws {
        try await enqueueDeletion(
            DeleteChatMessagePayload(subjectID: message.subjectID, target: .message(message.id)),
            ownerUserID: ownerUserID,
            operation: operation
        )
        let mediaAssetIDs = await cache.markDeleted(
            ownerUserID: ownerUserID,
            subjectID: message.subjectID,
            messageID: message.id,
            at: operation.localCreatedAt
        )
        if !mediaAssetIDs.isEmpty { await mediaCache?.evict(mediaAssetIDs: mediaAssetIDs) }
    }

    private func enqueueDeletion(
        _ payload: DeleteChatMessagePayload,
        ownerUserID: UUID,
        operation: SyncClientOperation
    ) async throws {
        try await pendingOperationStore.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: ownerUserID,
                operation: operation,
                operationKind: .deleteThreadMessage,
                idempotencyScope: "thread-chat:\(payload.subjectID.uuidString.lowercased())",
                requestData: try encoder.encode(payload)
            )
        )
    }

    /// Takes back a message the server has not confirmed. One that was never tried is
    /// removed from the queue and the chat, so it never goes out. One that was tried, or is
    /// sending now, may be on the server already, because its answer can get lost. Its send
    /// stops, and its next turn only makes sure that no earlier try can arrive after the
    /// delete, which waits in the queue behind it (`withdraw`). A failed one is no longer in
    /// the queue, so only the chat copy goes. A GIF's or a video's file goes with the message
    /// in every case.
    private func dropUnsentMessage(
        _ message: ThreadChatMessage,
        ownerUserID: UUID,
        operation: SyncClientOperation
    ) async throws -> ThreadChatDeletionResult {
        guard let operationID = message.clientOperationID else { throw ThreadChatServiceError.stillSending }
        var result = ThreadChatDeletionResult.removedFailedCopy
        if message.delivery == .sending {
            guard let waiting = try await waitingOperation(operationID, ownerUserID: ownerUserID),
                  !(try await otherMessagesWaitForThread(
                      of: waiting,
                      subjectID: message.subjectID,
                      ownerUserID: ownerUserID
                  ))
            else { throw ThreadChatServiceError.stillSending }
            if try await pendingOperationStore.discardUnsent(clientOperationID: operationID) {
                result = .cancelledBeforeSending
            } else {
                result = .awaitingConfirmation
                try await enqueueDeletion(
                    DeleteChatMessagePayload(
                        subjectID: message.subjectID, target: .sentBy(operationID: operationID),
                        sentMessageID: message.id
                    ),
                    ownerUserID: ownerUserID,
                    operation: operation
                )
            }
        }
        await cache.takeBackUnsent(
            ownerUserID: ownerUserID,
            subjectID: message.subjectID,
            clientOperationID: operationID
        )
        ThreadChatMediaFiles.delete(message.attachments ?? [])
        return result
    }

    private func waitingOperation(
        _ operationID: UUID,
        ownerUserID: UUID
    ) async throws -> PendingSyncOperationSnapshot? {
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage] {
            let operations = try await pendingOperationStore.inFlightOperations(ownerUserID: ownerUserID, kind: kind)
            if let found = operations.first(where: { $0.operation.id == operationID }) { return found }
        }
        return nil
    }

    /// The first message of a chat creates its thread, and messages queued after it wait for
    /// that thread. Taking the first one back could leave them without a chat.
    private func otherMessagesWaitForThread(
        of operation: PendingSyncOperationSnapshot,
        subjectID: UUID,
        ownerUserID: UUID
    ) async throws -> Bool {
        guard operation.operationKind == .createChatThreadWithMessage else { return false }
        let sends = try await pendingOperationStore.inFlightOperations(
            ownerUserID: ownerUserID,
            kind: .sendThreadMessage
        )
        return sends.contains { send in
            guard let data = send.requestData,
                  let payload = try? JSONDecoder().decode(SendChatMessagePayload.self, from: data)
            else { return false }
            return payload.subject.id == subjectID && payload.threadID == nil
        }
    }
}

extension PendingSyncOperationPersisting {
    /// The messages the user took back whose delete the server has not confirmed. A server
    /// result that still shows one must not bring it back.
    func chatDeletions(ownerUserID: UUID, subjectID: UUID? = nil) async -> ThreadChatPendingDeletions {
        let operations = (try? await inFlightOperations(ownerUserID: ownerUserID, kind: .deleteThreadMessage)) ?? []
        var deletions = ThreadChatPendingDeletions()
        for operation in operations {
            guard let data = operation.requestData,
                  let payload = try? JSONDecoder().decode(DeleteChatMessagePayload.self, from: data)
            else { continue }
            if let subjectID, payload.subjectID != subjectID { continue }
            let takenBackAt = operation.operation.localCreatedAt
            deletions.byMessageID[payload.messageID, default: takenBackAt].keepEarliest(takenBackAt)
            if case let .sentBy(operationID) = payload.target {
                deletions.bySendOperationID[operationID, default: takenBackAt].keepEarliest(takenBackAt)
                deletions.messageIDs[operationID] = payload.messageID
            }
        }
        return deletions
    }
}

private extension Date {
    nonisolated mutating func keepEarliest(_ other: Date) { self = min(self, other) }
}

nonisolated extension ThreadSummaryPage {
    /// The page without the newest message of a chat whose newest message the user took back.
    func hiding(_ deletions: ThreadChatPendingDeletions) -> ThreadSummaryPage {
        guard !deletions.isEmpty else { return self }
        return ThreadSummaryPage(
            changes: changes.map { change in
                guard let summary = change.summary, let last = summary.lastMessageID,
                      deletions.byMessageID[last] != nil else { return change }
                return Change(threadID: change.threadID, summary: summary.withoutLastMessage)
            },
            cursor: cursor
        )
    }
}
