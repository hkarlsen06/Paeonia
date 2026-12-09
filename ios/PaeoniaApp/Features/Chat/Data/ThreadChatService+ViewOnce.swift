import Foundation

/// The part of `ThreadChatServicing` that sends view-once messages and acts on them. Services
/// without a send queue, such as previews, refuse both.
protocol ThreadChatViewOnceServicing: Actor {
    /// Queues one photo or video the partner can open once. With `createThread`, it starts the chat.
    func queueViewOnceMessage( // swiftlint:disable:this function_parameter_count
        ownerUserID: UUID,
        coupleID: UUID,
        subject: ThreadChatSubject,
        threadID: UUID?,
        attachments: ThreadChatAttachmentsPayload,
        createThread: Bool,
        operation: SyncClientOperation
    ) async throws -> ThreadChatMessage
    /// Opens, keeps or notes a screenshot of a view-once message. The chat shows it at once,
    /// and it waits in the send queue while the phone is offline.
    func actOnViewOnce(
        ownerUserID: UUID,
        message: ThreadChatMessage,
        action: ThreadChatViewOnceAction,
        operation: SyncClientOperation
    ) async throws
}

extension ThreadChatViewOnceServicing {
    // swiftlint:disable:next function_parameter_count
    func queueViewOnceMessage(
        ownerUserID _: UUID,
        coupleID _: UUID,
        subject _: ThreadChatSubject,
        threadID _: UUID?,
        attachments _: ThreadChatAttachmentsPayload,
        createThread _: Bool,
        operation _: SyncClientOperation
    ) throws -> ThreadChatMessage {
        throw ThreadChatServiceError.unavailable
    }

    func actOnViewOnce(
        ownerUserID _: UUID,
        message _: ThreadChatMessage,
        action _: ThreadChatViewOnceAction,
        operation _: SyncClientOperation
    ) throws {
        throw ThreadChatServiceError.unavailable
    }
}

// Opening, keeping and the screenshot note of a view-once message (`docs/features/view-once.md`).
// Each waits in the send queue like a delete, and the chat shows it at once, so it works offline.
extension ThreadChatService {
    func actOnViewOnce(
        ownerUserID: UUID,
        message: ThreadChatMessage,
        action: ThreadChatViewOnceAction,
        operation: SyncClientOperation
    ) async throws {
        let payload = ActOnViewOnceMessagePayload(subjectID: message.subjectID, messageID: message.id, action: action)
        try await pendingOperationStore.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: ownerUserID,
                operation: operation,
                operationKind: .actOnViewOnceMessage,
                idempotencyScope: "thread-chat:\(message.subjectID.uuidString.lowercased())",
                requestData: try encoder.encode(payload)
            )
        )
        let date = operation.localCreatedAt
        await cache.updateMessage(ownerUserID: ownerUserID, subjectID: message.subjectID, messageID: message.id) {
            $0 = $0.applying(action, by: ownerUserID, at: date)
        }
        LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
    }

    /// The view-once actions waiting in the queue, oldest first.
    func pendingViewOnceActions(ownerUserID: UUID) async -> [ThreadChatPendingViewOnceAction] {
        let operations = (try? await pendingOperationStore.inFlightOperations(
            ownerUserID: ownerUserID,
            kind: .actOnViewOnceMessage
        )) ?? []
        return operations
            .sorted { $0.operation.clientSequence < $1.operation.clientSequence }
            .compactMap { operation in
                guard let data = operation.requestData,
                      let payload = try? JSONDecoder().decode(ActOnViewOnceMessagePayload.self, from: data)
                else { return nil }
                return ThreadChatPendingViewOnceAction(
                    messageID: payload.messageID,
                    action: payload.action,
                    userID: operation.ownerUserID,
                    at: operation.operation.localCreatedAt
                )
            }
    }

    /// A server result with the pending view-once actions applied. The files of every message
    /// it shows as opened or expired leave this phone, on both phones.
    func withViewOnceActions(
        _ incoming: [ThreadChatMessage],
        cached: [ThreadChatMessage],
        ownerUserID: UUID
    ) async -> [ThreadChatMessage] {
        let shown = ThreadChatMessage.applyingViewOnceActions(
            incoming, actions: await pendingViewOnceActions(ownerUserID: ownerUserID)
        )
        let seen = ThreadChatMessage.mediaAssetIDsSeenOnce(in: shown, comparedTo: cached)
        if !seen.isEmpty { await mediaCache?.evict(mediaAssetIDs: seen) }
        return shown
    }
}
