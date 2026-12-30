import Foundation

/// Sends a queued delete of a chat message the user took back. The chat already shows the
/// message as deleted. A delete that goes through changes nothing on this phone, except for
/// a message whose send had to finish first, which then shows as deleted here too.
struct DeleteChatMessageOperationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .deleteThreadMessage

    private let gateway: any ThreadChatGateway
    private let cache: any ThreadChatCaching
    private let mediaCache: (any MediaCacheEvicting)?

    init(
        gateway: any ThreadChatGateway,
        cache: any ThreadChatCaching,
        mediaCache: (any MediaCacheEvicting)? = nil
    ) {
        self.gateway = gateway
        self.cache = cache
        self.mediaCache = mediaCache
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let data = operation.requestData else {
            return .terminalFailure("Missing chat message delete payload")
        }
        let payload = try JSONDecoder().decodeQueuedPayload(DeleteChatMessagePayload.self, from: data)
        guard let messageID = try await messageToDelete(payload, operation: operation, context: context) else {
            return .retry(after: nil)
        }
        do {
            try await waitingOutALapse(of: operation.coupleID, gateway) {
                try await gateway.deleteMessage(messageID: messageID, operation: operation.operation)
            }
        } catch {
            guard isPermanentDeleteFailure(error) else { throw error }
            await cache.markDeleteRefused(
                ownerUserID: operation.ownerUserID, subjectID: payload.subjectID, messageID: messageID
            )
            return .terminalFailure("The chat message can't be deleted by this person")
        }
        if case .sentBy = payload.target { await showAsDeleted(messageID, payload: payload, operation: operation) }
        return .succeeded
    }

    /// The send ends first, whatever delay an earlier failure gave it. Waiting for it is no failure of the
    /// deletion, which then goes in the same run.
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        guard let data = operation.requestData,
              let payload = try? JSONDecoder().decode(DeleteChatMessagePayload.self, from: data),
              case let .sentBy(sendOperationID) = payload.target,
              let send = try await waitingSend(sendOperationID, operation, context: context) else { return false }
        if let last = send.lastAttemptAt, last < operation.operation.localCreatedAt {
            try await context.pendingOperationStore.endRetryDelay(clientOperationID: sendOperationID)
        }
        return true
    }

    private func waitingSend(
        _ sendOperationID: UUID, _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSnapshot? {
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage] {
            let waiting = try await context.pendingOperationStore.inFlightOperations(
                ownerUserID: operation.ownerUserID, kind: kind
            )
            if let send = waiting.first(where: { $0.operation.id == sendOperationID }) { return send }
        }
        return nil
    }

    /// Finds the message a tried send made. A copy in the chat cache means the server has it,
    /// whether the send's answer came back or the live query delivered the message first.
    /// Without one, a send still in the queue may yet reach the server, so this returns nil. One that is gone from
    /// the queue may have reached it too, since the paywall empties the cache and a send can end without an answer.
    /// The server answers the same to a message it never had as to one it deleted.
    private func messageToDelete(
        _ payload: DeleteChatMessagePayload,
        operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> UUID? {
        guard case let .sentBy(sendOperationID) = payload.target else { return payload.messageID }
        let cached = await cache.messages(ownerUserID: operation.ownerUserID, subjectID: payload.subjectID)
        if let sent = cached.first(where: {
            $0.clientOperationID == sendOperationID && $0.delivery == .sent
        }) {
            return sent.id
        }
        if try await waitingSend(sendOperationID, operation, context: context) != nil { return nil }
        return payload.messageID
    }

    private func showAsDeleted(
        _ messageID: UUID,
        payload: DeleteChatMessagePayload,
        operation: PendingSyncOperationSnapshot
    ) async {
        let mediaAssetIDs = await cache.markDeleted(
            ownerUserID: operation.ownerUserID,
            subjectID: payload.subjectID,
            messageID: messageID,
            at: operation.operation.localCreatedAt
        )
        if !mediaAssetIDs.isEmpty { await mediaCache?.evict(mediaAssetIDs: mediaAssetIDs) }
        LocalStoreChanges.post(.threadChat, ownerUserID: operation.ownerUserID)
    }

    /// Server rejections that trying again cannot fix. The Convex client puts the
    /// server's message in the error's description. A lost connection stays retryable.
    private nonisolated func isPermanentDeleteFailure(_ error: any Error) -> Bool {
        let description = String(describing: error).lowercased()
        return [
            "only the sender can delete a message",
            "active entitled thread access is required"
        ].contains { description.contains($0) }
    }
}

private extension ThreadChatCaching {
    /// Only change the local deletion note. A later server read supplies the real message again.
    func markDeleteRefused(ownerUserID: UUID, subjectID: UUID, messageID: UUID) {
        var cached = messages(ownerUserID: ownerUserID, subjectID: subjectID)
        guard let index = cached.firstIndex(where: { $0.id == messageID && $0.isDeleted }) else { return }
        cached[index].deleteRefused = true
        saveMessages(cached, ownerUserID: ownerUserID, subjectID: subjectID)
        LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
    }
}
