import Foundation

/// The end of a chat message that the person took back after a try whose answer never came. It is never sent again.
///
/// That try may have reached the server, or may still be on its way there. So the message first uses up its own
/// operation ID, with a deletion of itself. The server takes an ID once, in the same transaction as the write
/// (`runClientOperation`):
/// - It never had the message. Now it refuses the ID, so a try that arrives late makes nothing.
/// - It has the message, and refuses the ID here. The deletion that waits in the queue then takes the message away.
///
/// Every step can run again, so it ends the same when the app closes between two of them.
extension PendingSyncOperationHandling {
    // swiftlint:disable:next function_parameter_count
    func withdraw(
        _ send: PendingSyncOperationSnapshot, of payload: some ChatMessagePayload, before deletions: [WaitingDeletion],
        gateway: any ThreadChatGateway, uploader: (any DailyAnswerMediaUploading)?,
        imageCache: (any DailyAnswerMediaImageCacheWriting)?, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        let store = context.pendingOperationStore
        let messageID = payload.messageID(sentBy: send.operation)
        // Builds up to 1.1 left the ID out, and once the send is over nothing else knows it.
        let unnamed = try deletions.filter { $0.payload.sentMessageID == nil }.map { deletion in
            var payload = deletion.payload
            payload.sentMessageID = messageID
            return (deletion.id, try JSONEncoder().encode(payload))
        }
        if !unnamed.isEmpty {
            try await store.rewrite(Dictionary(unnamed) { $1 }, discarding: [])
        }
        try await gateway.useUp(send.operation, of: messageID)
        // Those builds also counted every look at the send as a failure of the deletion.
        for deletion in deletions { try await store.endRetryDelay(clientOperationID: deletion.id) }
        ThreadChatMediaFiles.delete(payload.attachments?.pendingAttachments ?? [])
        await ThreadChatSendAttachments.evictFinishedUploads(of: payload, with: uploader, from: imageCache)
        return .terminalFailure("Taken back before it reached the server")
    }
}

/// A deletion in the queue, of a message whose send was tried.
nonisolated struct WaitingDeletion {
    let id: UUID
    let payload: DeleteChatMessagePayload
}

private extension ThreadChatGateway {
    /// Only the refusal of the ID itself says that the server has the message. Any other error leaves the send in line.
    func useUp(_ send: SyncClientOperation, of messageID: UUID) async throws {
        do {
            try await deleteMessage(messageID: messageID, operation: send)
        } catch let error as PaeoniaConvexError where error == .operationTaken {}
    }
}

nonisolated extension ChatMessagePayload {
    /// The ID the server gives the message. Every send names it, and a text takes its operation's ID.
    func messageID(sentBy operation: SyncClientOperation) -> UUID {
        voice?.messageID ?? attachments?.messageID ?? operation.id
    }
}

extension PendingSyncOperationPersisting {
    /// The deletions behind the sends that the person took back, by the send's operation ID. Throws when the phone
    /// can't tell, so nothing is sent on a guess. A deletion that stopped or that no screen shows counts too.
    func deletionsOfSends(ownerUserID: UUID) async throws -> [UUID: [WaitingDeletion]] {
        let kind = SyncPendingOperationKind.deleteThreadMessage
        let deletions = if let all = try await operationsForMediaRetention(ownerUserID: ownerUserID, kind: kind) {
            all
        } else {
            try await inFlightOperations(ownerUserID: ownerUserID, kind: kind)
        }
        var bySend: [UUID: [WaitingDeletion]] = [:]
        for deletion in deletions {
            guard let data = deletion.requestData,
                  let payload = try? JSONDecoder().decode(DeleteChatMessagePayload.self, from: data),
                  case let .sentBy(send) = payload.target else { continue }
            bySend[send, default: []].append(WaitingDeletion(id: deletion.operation.id, payload: payload))
        }
        return bySend
    }

    func deletions(of send: PendingSyncOperationSnapshot) async throws -> [WaitingDeletion] {
        try await deletionsOfSends(ownerUserID: send.ownerUserID)[send.operation.id] ?? []
    }
}
