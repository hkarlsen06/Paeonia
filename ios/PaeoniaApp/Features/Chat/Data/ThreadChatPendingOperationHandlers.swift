import Foundation

struct CreateChatThreadOperationHandler: ChatSendHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .createChatThreadWithMessage

    fileprivate let gateway: any ThreadChatGateway
    fileprivate let cache: any ThreadChatCaching
    fileprivate let mediaUploadService: (any DailyAnswerMediaUploading)?
    fileprivate let imageCache: (any DailyAnswerMediaImageCacheWriting)?

    func reconcile(
        _ receipt: OperationAcknowledgment, for operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        try await confirmReceipt(receipt, operation, as: CreateChatThreadPayload.self, context: context)
    }

    init(
        gateway: any ThreadChatGateway,
        cache: any ThreadChatCaching,
        mediaUploadService: (any DailyAnswerMediaUploading)? = nil,
        imageCache: (any DailyAnswerMediaImageCacheWriting)? = nil
    ) {
        self.gateway = gateway
        self.cache = cache
        self.mediaUploadService = mediaUploadService
        self.imageCache = imageCache
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let data = operation.requestData else {
            return .terminalFailure("Missing daily question thread payload")
        }
        let payload = try JSONDecoder().decodeQueuedPayload(CreateChatThreadPayload.self, from: data)
        guard isInCurrentCouple(payload.coupleID, context: context) else {
            await markChatMessageFailed(operation, cache: cache)
            return .terminalFailure("The chat belongs to an earlier relationship")
        }
        if let ended = try await withdrawIfTakenBack(operation, of: payload, context: context) { return ended }
        if operation.hasMissedItsDay() {
            try await failMessagesWaitingForThread(of: payload.subject, operation, context: context)
            return try await refuseChatMessage(operation, Self.missedItsDay, context: context, in: cache)
        }
        let uploads = try await upload(operation, of: payload, context: context)
        guard case let .ready(mediaAssetIDs) = uploads else {
            try await failMessagesWaitingForThread(of: payload.subject, operation, context: context)
            return try await refuseChatMessage(operation, Self.missingFile, context: context, in: cache)
        }
        let response: ThreadChatMessageResponse
        do {
            response = try await waitingOutALapse(of: payload.coupleID, gateway) {
                try await gateway.createThreadWithMessage(
                    payload, mediaAssetIDs: mediaAssetIDs, operation: operation.operation
                )
            }
        } catch {
            guard isPermanentChatFailure(error) else { throw error }
            if try await isWaitingForItsMemory(payload.subject, operation, context: context) {
                return .retry(after: nil)
            }
            await imageCache?.evict(mediaAssetIDs: mediaAssetIDs)
            try await failMessagesWaitingForThread(of: payload.subject, operation, context: context)
            return try await refuseChatMessage(
                operation, "The chat is no longer available", context: context, in: cache
            )
        }
        await confirmSent(operation, response: response, mediaAssetIDs: mediaAssetIDs, of: payload, context: context)
        return .succeeded
    }

    private func upload(
        _ operation: PendingSyncOperationSnapshot, of payload: CreateChatThreadPayload, context: SyncContext
    ) async throws -> ThreadChatSendAttachments.Outcome {
        let outcome = try await waitingOutALapse(of: payload.coupleID, gateway) {
            try await ThreadChatSendAttachments.upload(
                operation, of: payload, with: mediaUploadService, imageCache: imageCache
            )
        }
        // The files may start before the message's turn (`startsFilesEarly`), and the message may not.
        if case let .ready(ids) = outcome, !ids.isEmpty,
           try await waitsForEarlierWrite(operation, context: context) { throw UploadUnderway() }
        return outcome
    }

    nonisolated var showsGivenUpWrites: Bool { true }

    func recoverUnconfirmed(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        await recoverChatMessage(operation, context: context, in: cache)
    }

    func recoverUnsent(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        guard await recoverChatMessage(operation, neverArrived: true, context: context, in: cache) else { return false }
        if let payload = operation.requestData.flatMap({
            try? JSONDecoder().decode(CreateChatThreadPayload.self, from: $0)
        }), await cache.threadID(of: payload.subject, coupleID: payload.coupleID, owner: operation.ownerUserID) == nil {
            try? await failMessagesWaitingForThread(of: payload.subject, operation, context: context)
        }
        return true
    }

    func gaveUp(on operation: PendingSyncOperationSnapshot, context _: SyncContext) async {
        await markChatMessageFailed(operation, cache: cache)
        await ThreadChatSendAttachments.evictFinishedUploads(
            of: operation, as: CreateChatThreadPayload.self, with: mediaUploadService, from: imageCache
        )
    }

    // swiftlint:disable:next async_without_await
    func didRecordSuccess(of operation: PendingSyncOperationSnapshot) async {
        ThreadChatSendAttachments.deleteFiles(of: operation, as: CreateChatThreadPayload.self)
    }

    nonisolated func timeLimit(for operation: PendingSyncOperationSnapshot) -> Duration? {
        ThreadChatSendAttachments.timeLimit(of: operation, as: CreateChatThreadPayload.self)
    }

    func isTakenBack(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        (try? await onlyDeletes(operation, context: context)) == true
    }

    func onlyDeletes(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        try await !context.pendingOperationStore.deletions(of: operation).isEmpty
    }

    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        if try await onlyDeletes(operation, context: context) { return false }
        if try await operation.waitsForItsMemory(in: context) { return true }
        return try await operation.waitsForFilesSentBefore(in: context)
    }

    nonisolated var sendsFilesInBackground: Bool { true }

    nonisolated func startsFilesEarly(_ operation: PendingSyncOperationSnapshot) -> Bool { operation.hasNewFiles }

    /// A comment on a memory this phone saved but has not sent yet. The server does not have the
    /// memory, so the comment waits for it, and moves with it if it joins the partner's memory.
    private func isWaitingForItsMemory(
        _ subject: ThreadChatSubject,
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> Bool {
        guard case let .memory(memoryID) = subject else { return false }
        return try await context.pendingOperationStore
            .inFlightOperations(ownerUserID: operation.ownerUserID, kind: .createMemory)
            .contains { $0.requestData.flatMap(MemoryPendingOperationRefresh.memoryID(in:)) == memoryID }
    }

    /// Messages queued while this thread was being created wait for its id. The
    /// thread will never exist now, so they would wait forever. Show them as failed,
    /// so the person can send them again. One its chat can't save keeps waiting, and the drain
    /// decides about it when it gives up.
    private func failMessagesWaitingForThread(
        of subject: ThreadChatSubject,
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws {
        let store = context.pendingOperationStore
        let sender = SendChatMessageOperationHandler(gateway: gateway, cache: cache)
        let sends = try await store.inFlightOperations(ownerUserID: operation.ownerUserID, kind: .sendThreadMessage)
        for waiting in sends {
            guard let data = waiting.requestData,
                  let payload = try? JSONDecoder().decode(
                    SendChatMessagePayload.self,
                    from: data
                  ),
                  payload.subject == subject,
                  payload.threadID == nil
            else { continue }
            guard await sender.keepRefusedChatMessage(waiting, context: context, in: cache) else { continue }
            try await store.markTerminalFailure(
                clientOperationID: waiting.operation.id,
                errorDescription: "The chat this message waited for was refused",
                at: Date()
            )
        }
    }
}

struct SendChatMessageOperationHandler: ChatSendHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .sendThreadMessage

    fileprivate let gateway: any ThreadChatGateway
    fileprivate let cache: any ThreadChatCaching
    fileprivate let mediaUploadService: (any DailyAnswerMediaUploading)?
    fileprivate let imageCache: (any DailyAnswerMediaImageCacheWriting)?

    func reconcile(
        _ receipt: OperationAcknowledgment, for operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        try await confirmReceipt(receipt, operation, as: SendChatMessagePayload.self, context: context)
    }

    init(
        gateway: any ThreadChatGateway,
        cache: any ThreadChatCaching,
        mediaUploadService: (any DailyAnswerMediaUploading)? = nil,
        imageCache: (any DailyAnswerMediaImageCacheWriting)? = nil
    ) {
        self.gateway = gateway
        self.cache = cache
        self.mediaUploadService = mediaUploadService
        self.imageCache = imageCache
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let data = operation.requestData else {
            return .terminalFailure("Missing thread message payload")
        }
        let payload = try JSONDecoder().decodeQueuedPayload(
            SendChatMessagePayload.self,
            from: data
        )
        guard isInCurrentCouple(payload.coupleID, context: context) else {
            await markChatMessageFailed(operation, cache: cache)
            return .terminalFailure("The chat belongs to an earlier relationship")
        }
        if let ended = try await withdrawIfTakenBack(operation, of: payload, context: context) { return ended }
        if operation.hasMissedItsDay() {
            return try await refuseChatMessage(operation, Self.missedItsDay, context: context, in: cache)
        }
        let cachedThreadID = await cache.threadID(
            of: payload.subject, coupleID: payload.coupleID, owner: operation.ownerUserID
        )
        guard let threadID = payload.threadID ?? cachedThreadID else {
            return .retry(after: nil)
        }

        let uploads = try await upload(operation, of: payload, context: context)
        guard case let .ready(mediaAssetIDs) = uploads else {
            return try await refuseChatMessage(operation, Self.missingFile, context: context, in: cache)
        }
        let response: ThreadChatMessageResponse
        do {
            response = try await waitingOutALapse(of: payload.coupleID, gateway) {
                try await gateway.sendMessage(
                    threadID: threadID, payload: payload, mediaAssetIDs: mediaAssetIDs, operation: operation.operation
                )
            }
        } catch {
            guard isPermanentChatFailure(error) else { throw error }
            await imageCache?.evict(mediaAssetIDs: mediaAssetIDs)
            return try await refuseChatMessage(operation, "Thread message was rejected", context: context, in: cache)
        }
        await confirmSent(operation, response: response, mediaAssetIDs: mediaAssetIDs, of: payload, context: context)
        return .succeeded
    }

    private func upload(
        _ operation: PendingSyncOperationSnapshot, of payload: SendChatMessagePayload, context: SyncContext
    ) async throws -> ThreadChatSendAttachments.Outcome {
        let outcome = try await waitingOutALapse(of: payload.coupleID, gateway) {
            try await ThreadChatSendAttachments.upload(
                operation, of: payload, with: mediaUploadService, imageCache: imageCache
            )
        }
        // The files may start before the message's turn (`startsFilesEarly`), and the message may not.
        if case let .ready(ids) = outcome, !ids.isEmpty,
           try await waitsForEarlierWrite(operation, context: context) { throw UploadUnderway() }
        return outcome
    }

    nonisolated var showsGivenUpWrites: Bool { true }

    func recoverUnconfirmed(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        await recoverChatMessage(operation, context: context, in: cache)
    }

    func recoverUnsent(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        await recoverChatMessage(operation, neverArrived: true, context: context, in: cache)
    }

    func gaveUp(on operation: PendingSyncOperationSnapshot, context _: SyncContext) async {
        await markChatMessageFailed(operation, cache: cache)
        await ThreadChatSendAttachments.evictFinishedUploads(
            of: operation, as: SendChatMessagePayload.self, with: mediaUploadService, from: imageCache
        )
    }

    // swiftlint:disable:next async_without_await
    func didRecordSuccess(of operation: PendingSyncOperationSnapshot) async {
        ThreadChatSendAttachments.deleteFiles(of: operation, as: SendChatMessagePayload.self)
    }

    nonisolated func timeLimit(for operation: PendingSyncOperationSnapshot) -> Duration? {
        ThreadChatSendAttachments.timeLimit(of: operation, as: SendChatMessagePayload.self)
    }

    func isTakenBack(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        (try? await onlyDeletes(operation, context: context)) == true
    }

    func onlyDeletes(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        try await !context.pendingOperationStore.deletions(of: operation).isEmpty
    }

    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        if try await onlyDeletes(operation, context: context) { return false }
        if try await operation.waitsForItsMemory(in: context) { return true }
        return try await operation.waitsForFilesSentBefore(in: context)
    }

    nonisolated var sendsFilesInBackground: Bool { true }

    nonisolated func startsFilesEarly(_ operation: PendingSyncOperationSnapshot) -> Bool { operation.hasNewFiles }
}

/// A handler that sends a chat message, and what it keeps on this phone.
private nonisolated protocol ChatSendHandling: PendingSyncOperationHandling {
    var gateway: any ThreadChatGateway { get }
    var mediaUploadService: (any DailyAnswerMediaUploading)? { get }
    var cache: any ThreadChatCaching { get }
    var imageCache: (any DailyAnswerMediaImageCacheWriting)? { get }
}

private extension ChatSendHandling {
    static var missingFile: String { "An attachment is no longer on this phone" }

    /// Nil for a message that still goes.
    func withdrawIfTakenBack(
        _ operation: PendingSyncOperationSnapshot, of payload: some ChatMessagePayload, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult? {
        let deletions = try await context.pendingOperationStore.deletions(of: operation)
        guard !deletions.isEmpty else { return nil }
        if let first = payload as? CreateChatThreadPayload {
            try await handOnTheChat(of: first, operation, in: cache, context: context)
        }
        return try await withdraw(
            operation, of: payload, before: deletions, gateway: gateway, uploader: mediaUploadService,
            imageCache: imageCache, context: context
        )
    }

    func confirmReceipt<Payload: ChatMessagePayload & Decodable>(
        _ receipt: OperationAcknowledgment, _ operation: PendingSyncOperationSnapshot,
        as type: Payload.Type, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard receipt.committed, let data = operation.requestData else { throw PendingSyncOperationPayloadError() }
        let payload = try JSONDecoder().decodeQueuedPayload(type, from: data)
        let owner = operation.ownerUserID
        if receipt.unavailable == true {
            // An edit, deletion or expired view-once message must never regain
            // the old body from a pending bubble. A live read supplies any edit.
            await cache.discardUnsent(
                ownerUserID: owner, subjectID: payload.subject.id, clientOperationID: operation.operation.id
            )
            LocalStoreChanges.post(.threadChat, ownerUserID: owner)
            return .succeeded
        }
        let expectedID = payload.messageID(sentBy: operation.operation)
        let expectedCount = payload.voice == nil ? (payload.attachments?.items.count ?? 0) : 1
        guard let thread = receipt.threadID, let message = receipt.messageID, message == expectedID,
              let assets = receipt.mediaAssetIDs, Set(assets).count == expectedCount, assets.count == expectedCount
        else {
            throw ContentProtectionError.staleRevision
        }
        if let known = (payload as? SendChatMessagePayload)?.threadID, known != thread {
            throw ContentProtectionError.staleRevision
        }
        await confirmSent(
            operation, response: .init(threadID: thread, messageID: message), mediaAssetIDs: assets, of: payload,
            context: context
        )
        return .succeeded
    }

    /// Replaces the message shown while sending with the one the server confirmed. One the person took back meanwhile
    /// is stored as deleted, since its delete can wait a while and the chat's card shows what is stored.
    func confirmSent(
        _ operation: PendingSyncOperationSnapshot,
        response: ThreadChatMessageResponse,
        mediaAssetIDs: [UUID],
        of payload: some ChatMessagePayload,
        context: SyncContext
    ) async {
        let isTakenBack = await isTakenBack(operation, context: context)
        await cache.confirm(
            ThreadChatConfirmedSend(
                subject: payload.subject,
                coupleID: payload.coupleID,
                clientOperationID: operation.operation.id,
                threadID: response.threadID,
                messageID: response.messageID,
                body: payload.body,
                senderUserID: operation.ownerUserID,
                createdAt: operation.operation.localCreatedAt,
                mediaAssetIDs: mediaAssetIDs,
                mediaType: payload.voice != nil ? "voice" : payload.attachments?.items.first?.kind.serverMediaType,
                isTakenBack: isTakenBack
            ),
            ownerUserID: operation.ownerUserID
        )
        if isTakenBack { await imageCache?.evict(mediaAssetIDs: mediaAssetIDs) }
        LocalStoreChanges.post(.threadChat, ownerUserID: operation.ownerUserID)
    }
}

extension ThreadChatCaching {
    func threadID(of subject: ThreadChatSubject, coupleID: UUID, owner: UUID) -> UUID? {
        summaries(ownerUserID: owner).first { $0.subject == subject && $0.coupleID == coupleID }?.threadID
    }
}

/// A message belongs to the couple it was written in. Once the user is in another couple, it
/// is refused here instead of being sent to the new one. While no couple is active, such as
/// a lapsed subscription, the server decides.
private nonisolated func isInCurrentCouple(_ coupleID: UUID, context: SyncContext) -> Bool {
    context.session.activeCoupleID.map { $0 == coupleID } ?? true
}

/// Runs one step of a send, or a deletion. When the server refuses it because the couple has no subscription, it waits
/// (`SubscriptionEnded`). The server says the same about a chat, a memory or a story that was deleted, so this asks it
/// about the subscription. As long as it can't tell, the write waits too.
func waitingOutALapse<Value>(
    of coupleID: UUID?, _ gateway: any ThreadChatGateway, _ step: () async throws -> Value
) async throws -> Value {
    do {
        return try await step()
    } catch {
        let refusal = String(describing: error).lowercased()
        guard let coupleID, refusal.contains("active entitled"), refusal.contains("access is required"),
              (try? await gateway.hasAccess(coupleID: coupleID)) != true else { throw error }
        try Task.checkCancellation()
        throw SubscriptionEnded()
    }
}

/// Server rejections that sending again cannot fix. The Convex client puts the
/// server's message in the error's description. Everything else, such as a lost
/// connection, stays retryable.
private nonisolated func isPermanentChatFailure(_ error: any Error) -> Bool {
    let description = String(describing: error).lowercased()
    return [
        "you must answer this daily question",
        "daily question thread requires both partners",
        "daily question was not found",
        // The memory, the story or the chat was deleted while the message waited (`waitingOutALapse`).
        "active entitled memory access is required",
        "active entitled story access is required",
        "active entitled thread access is required",
        "message sender must be an active visible thread member",
        "thread message body is too long",
        "reply target must be in the same thread",
        "reply target is not available"
    ].contains { description.contains($0) }
}

/// Shows the message as failed in the open chat. The drain records the operation
/// as finished after the handler returns.
private func markChatMessageFailed(
    _ operation: PendingSyncOperationSnapshot,
    cache: any ThreadChatCaching
) async {
    await cache.markFailed(
        ownerUserID: operation.ownerUserID,
        clientOperationID: operation.operation.id
    )
    LocalStoreChanges.post(.threadChat, ownerUserID: operation.ownerUserID)
}
