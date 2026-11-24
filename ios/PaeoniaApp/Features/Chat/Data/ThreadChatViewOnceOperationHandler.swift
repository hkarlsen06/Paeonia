import Foundation

/// Sends a queued open, keep or screenshot of a view-once message. The chat already shows the
/// change (`ThreadChatService.actOnViewOnce`), so a send that goes through changes nothing on
/// this phone. A keep the server refuses because the message is gone drops the "Saved by you"
/// note and the files, and tells the open chat, which shows a banner.
struct ActOnViewOnceMessageOperationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .actOnViewOnceMessage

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
        context _: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let data = operation.requestData else {
            return .terminalFailure("Missing view-once action payload")
        }
        let payload = try JSONDecoder().decodeQueuedPayload(ActOnViewOnceMessagePayload.self, from: data)
        do {
            try await gateway.actOnViewOnceMessage(
                messageID: payload.messageID, action: payload.action, operation: operation.operation
            )
        } catch {
            guard case let .server(code?, _)? = error as? PaeoniaConvexError else { throw error }
            if code == Self.goneCode {
                if payload.action == .save { await showGone(payload, ownerUserID: operation.ownerUserID) }
                return .terminalFailure("The view-once message is gone")
            }
            // No access, or a message that is not there or not view-once. A lost connection or
            // too many requests stays retryable.
            guard [PaeoniaConvexError.accessDeniedCode, "23514"].contains(code) else { throw error }
            return .terminalFailure("The view-once action was refused")
        }
        return .succeeded
    }

    /// The server's code for a message that is too late to open or keep.
    private static let goneCode = "view_once_gone"

    /// A keep refused as gone. The chat stops saying it was kept, and the next server result
    /// shows the message opened or expired. Files this phone still has for it leave it.
    private func showGone(_ payload: ActOnViewOnceMessagePayload, ownerUserID: UUID) async {
        let before = await cache.updateMessage(
            ownerUserID: ownerUserID, subjectID: payload.subjectID, messageID: payload.messageID
        ) { message in
            guard message.savedByUserID == ownerUserID else { return }
            message.savedByUserID = nil
        }
        if let before, !before.mediaAssetIDs.isEmpty {
            await mediaCache?.evict(mediaAssetIDs: before.mediaAssetIDs)
        }
        LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
        await MainActor.run {
            NotificationCenter.default.post(name: .threadChatViewOnceGone, object: payload.messageID)
        }
    }
}
