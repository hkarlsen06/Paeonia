import Foundation

/// What a person sends to "Just us" around a call that did not happen: a voice or video message
/// after no answer, and the reply that goes with a decline. Each replies to the call's row. The
/// call's window does not get the app's environment, so nothing here uses a chat view model. Each
/// send goes into the offline outbox like a message from the chat, and the outbox then sends once,
/// as a reply typed under a notification does (`NotificationQuickActionHandler`).
nonisolated enum CallFollowUp {
    /// Who sends, and in which couple's chat.
    struct Account: Equatable, Sendable {
        let userID: UUID
        let coupleID: UUID
    }

    /// Queues a voice message in "Just us" as a reply to the row of the call `callID`, then sends
    /// the outbox once. The missed call's row was written when the call ended, so the message
    /// lands right below it.
    static func sendVoice(data: Data, durationMs: Int, replyingTo callID: UUID, from account: Account) async throws {
        let service = ThreadChatServiceFactory.makeDefault()
        let threadID = await coupleThreadID(of: account, in: service)
        let replyTo = await callRow(callID, of: account, in: service)
        let subjectID = ThreadChatSubject.couple.id
        let isCreating = await service.hasPendingThreadCreation(
            ownerUserID: account.userID, coupleID: account.coupleID, subjectID: subjectID)
        let reserve = await SyncClientOperationFactory.shared.makeOperation()
        let finalize = await SyncClientOperationFactory.shared.makeOperation()
        let send = await SyncClientOperationFactory.shared.makeOperation()
        _ = try await service.queueVoiceMessage(
            ownerUserID: account.userID,
            coupleID: account.coupleID,
            subject: .couple,
            threadID: threadID,
            voice: ThreadChatVoicePayload(
                messageID: UUID(),
                data: data,
                durationMs: durationMs,
                reserveOperation: reserve,
                finalizeOperation: finalize,
                transcript: nil
            ),
            // The phone may not have read the chat's thread yet. The server then joins the
            // message to the thread the call's row is in.
            createThread: threadID == nil && !isCreating,
            replyTo: replyTo,
            operation: send
        )
        LocalStoreChanges.post(.threadChat, ownerUserID: account.userID)
        Task { await flush(from: account) }
    }

    /// Prepares a recorded video as the chat's composer prepares a picked one, queues it in "Just
    /// us" as a video message replying to the row of the call `callID`, then sends the outbox
    /// once. The recording stays until the outbox holds the prepared video, so after any failure
    /// the person can try again.
    static func sendVideo(
        recording: URL, ticket: VideoPreparation.Ticket, replyingTo callID: UUID, from account: Account
    ) async throws {
        let video = try await VideoPreparation.prepare(
            source: recording, into: ThreadChatMediaFiles.directory, cap: .threeMinutes, ticket: ticket,
            keepsSource: .always)
        let service = ThreadChatServiceFactory.makeDefault()
        let threadID = await coupleThreadID(of: account, in: service)
        let isCreating = await service.hasPendingThreadCreation(
            ownerUserID: account.userID, coupleID: account.coupleID, subjectID: ThreadChatSubject.couple.id)
        let replyTo = await callRow(callID, of: account, in: service)
        let reserve = await SyncClientOperationFactory.shared.makeOperation()
        let finalize = await SyncClientOperationFactory.shared.makeOperation()
        let send = await SyncClientOperationFactory.shared.makeOperation()
        let item = ThreadChatAttachmentsPayload.Item(
            kind: .video,
            local: .file(name: video.fileURL.lastPathComponent),
            width: video.width,
            height: video.height,
            durationMs: video.durationMs,
            reserveOperation: reserve,
            finalizeOperation: finalize,
            accessibilityText: nil
        )
        do {
            _ = try await service.queueMessage(
                ownerUserID: account.userID,
                coupleID: account.coupleID,
                subject: .couple,
                threadID: threadID,
                body: "",
                attachments: ThreadChatAttachmentsPayload(messageID: UUID(), items: [item]),
                createThread: threadID == nil && !isCreating,
                replyTo: replyTo,
                operation: send
            )
        } catch {
            // Nothing names the prepared file. The recording stays for the next try.
            try? FileManager.default.removeItem(at: video.fileURL)
            throw error
        }
        try? FileManager.default.removeItem(at: recording)
        LocalStoreChanges.post(.threadChat, ownerUserID: account.userID)
        Task { await flush(from: account) }
    }

    /// Saves the reply that goes with declining the call `callID`, before anything goes to the
    /// server, so it survives a lost connection, a crash and a race with the ring. "Just us"
    /// shows it as sending. `flush` sends it.
    static func queueDeclineReply(_ text: String, callID: UUID, from account: Account) async throws {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        let operation = await SyncClientOperationFactory.shared.makeOperation()
        let payload = DeclineCallReplyPayload(callID: callID, coupleID: account.coupleID, body: body)
        guard let local = PaeoniaLocalStore.sharedIfAvailable else { throw ContentProtectionError.locked }
        let store = SwiftDataPendingSyncOperationRepository(container: local.container)
        try await store.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: account.userID,
                operation: operation,
                operationKind: .declineCallWithReply,
                idempotencyScope: "thread-chat:\(ThreadChatSubject.couple.id.uuidString.lowercased())",
                requestData: try JSONEncoder().encode(payload)
            )
        )
        await FileThreadChatCache.shared.append(
            payload.sendingCopy(operation: operation, senderUserID: account.userID),
            ownerUserID: account.userID
        )
        LocalStoreChanges.post(.threadChat, ownerUserID: account.userID)
    }

    /// Sends the outbox once, which carries what this phone saved for "Just us".
    static func flush(from account: Account) async {
        await NotificationQuickActionHandler.flushOutbox(ownerUserID: account.userID, coupleID: account.coupleID)
    }

    /// What the partner wrote in "Just us" after the call `callID` left its row there, such as
    /// the reply they declined it with. Read from the chat as this phone has it, so the caller
    /// never sees a reply that was not saved. Nil while there is none.
    static func partnerReply(to callID: UUID, in messages: [ThreadChatMessage], from partnerUserID: UUID?) -> String? {
        guard let row = messages.first(where: { $0.id == callID && $0.call != nil }) else { return nil }
        let replies = messages.filter { message in
            message.createdAt > row.createdAt && message.senderUserID != row.senderUserID
                && (partnerUserID == nil || message.senderUserID == partnerUserID)
                && !message.isDeleted && message.call == nil && !message.body.isEmpty
        }
        let first = replies.min { $0.createdAt < $1.createdAt }
        return first?.body
    }

    /// Follows "Just us" while the caller iterates, and yields the partner's reply to the call
    /// `callID` each time the chat changes. The chat's thread may reach this phone a moment after
    /// the call ends, so it waits for it.
    static func partnerReplies(to callID: UUID, account: Account, partnerUserID: UUID?) -> AsyncStream<String?> {
        AsyncStream { continuation in
            let task = Task {
                let service = ThreadChatServiceFactory.makeDefault()
                let subjectID = ThreadChatSubject.couple.id
                var threadID = await coupleThreadID(of: account, in: service)
                while threadID == nil, !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    threadID = await coupleThreadID(of: account, in: service)
                }
                guard let threadID, !Task.isCancelled else { return continuation.finish() }
                for await _ in service.liveMessageUpdates(
                    ownerUserID: account.userID, subjectID: subjectID, threadID: threadID
                ) {
                    let messages = await service.cachedMessages(ownerUserID: account.userID, subjectID: subjectID)
                    continuation.yield(partnerReply(to: callID, in: messages, from: partnerUserID))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The row of the call `callID` as a reply target, once this phone has it. The server refuses
    /// a reply to a row it has not written, so before the row arrives the message goes without
    /// the quote rather than not at all.
    private static func callRow(
        _ callID: UUID, of account: Account, in service: any ThreadChatServicing
    ) async -> ThreadChatItemID? {
        let messages = await service.cachedMessages(ownerUserID: account.userID, subjectID: ThreadChatSubject.couple.id)
        return messages.contains { $0.id == callID && $0.call != nil } ? .message(callID) : nil
    }

    private static func coupleThreadID(of account: Account, in service: any ThreadChatServicing) async -> UUID? {
        let summaries = await service.cachedThreadSummaries(ownerUserID: account.userID)
        let chat = summaries.first { $0.subject == .couple && $0.coupleID == account.coupleID }
        return chat?.threadID
    }
}

/// A queued decline with a reply. Its outbox operation's id becomes the reply's message id on the
/// server, so sending it again writes nothing more.
nonisolated struct DeclineCallReplyPayload: Codable, Equatable, Sendable {
    let callID: UUID
    let coupleID: UUID
    let body: String

    /// The copy "Just us" shows while the reply is still sending, quoting the call as the server's
    /// copy will.
    func sendingCopy(operation: SyncClientOperation, senderUserID: UUID) -> ThreadChatMessage {
        ThreadChatMessage(
            id: operation.id,
            threadID: nil,
            subjectID: ThreadChatSubject.couple.id,
            senderUserID: senderUserID,
            body: body,
            createdAt: operation.localCreatedAt,
            clientOperationID: operation.id,
            delivery: .sending,
            voice: nil,
            attachments: nil,
            replyTo: .message(callID),
            coupleID: coupleID
        )
    }
}

nonisolated protocol CallReplyDeclining: Sendable {
    func declineCall(callID: UUID, reply: String, operation: SyncClientOperation) async throws -> DeclinedCallReply
}

extension CallBackend: CallReplyDeclining {}

/// Sends a queued decline with a reply. It calls only `calls:decline_call`, which ends the ring
/// if the call still rings and writes the reply in one step. A second call to
/// `send_thread_message` with the same operation id would fail the server's replay check.
struct DeclineCallReplyOperationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .declineCallWithReply

    private let backend: any CallReplyDeclining
    private let cache: any ThreadChatCaching

    init(backend: any CallReplyDeclining = CallBackend(), cache: any ThreadChatCaching) {
        self.backend = backend
        self.cache = cache
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let data = operation.requestData else {
            return .terminalFailure("Missing decline reply payload")
        }
        let payload = try JSONDecoder().decodeQueuedPayload(DeclineCallReplyPayload.self, from: data)
        // A reply belongs to the couple the call was in.
        guard operation.ownerUserID == context.session.userID else { throw ContentProtectionError.revoked }
        if let coupleID = context.session.activeCoupleID, coupleID != payload.coupleID {
            await markFailed(operation)
            return .terminalFailure("The call belongs to an earlier relationship")
        }
        if operation.hasMissedItsDay() {
            return try await refuseChatMessage(operation, Self.missedItsDay, context: context, in: cache)
        }
        let generation = await cache.recoveryGeneration()
        let declined: DeclinedCallReply
        do {
            declined = try await backend.declineCall(
                callID: payload.callID, reply: payload.body, operation: operation.operation)
        } catch {
            guard Self.isPermanent(error) else { throw error }
            return try await refuseChatMessage(
                operation, "The reply to the call was refused", context: context, in: cache
            )
        }
        if declined.unavailable == true {
            guard declined.replyMessageID == nil else { throw ContentProtectionError.staleRevision }
            return await discardOriginal(operation)
        }
        return try await finish(declined, operation, payload, context, generation)
    }

    func reconcile(
        _ receipt: OperationAcknowledgment, for operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard receipt.committed, operation.operationKind == operationKind, let data = operation.requestData,
              operation.ownerUserID == context.session.userID, receipt.memoryID == nil else {
            throw ContentProtectionError.staleRevision
        }
        let payload = try JSONDecoder().decodeQueuedPayload(DeclineCallReplyPayload.self, from: data)
        guard receipt.callID == payload.callID, context.session.activeCoupleID == payload.coupleID,
              context.session.relationshipCoupleID == payload.coupleID,
              operation.coupleID == nil || operation.coupleID == payload.coupleID else {
            throw ContentProtectionError.staleRevision
        }
        if receipt.unavailable == true {
            guard receipt.threadID == nil, receipt.messageID == nil, receipt.mediaAssetIDs == nil else {
                throw ContentProtectionError.staleRevision
            }
            return await discardOriginal(operation)
        }
        guard let threadID = receipt.threadID,
              receipt.mediaAssetIDs == (receipt.messageID == nil ? nil : []) else {
            throw ContentProtectionError.staleRevision
        }
        let response = DeclinedCallReply(replyMessageID: receipt.messageID, threadID: threadID)
        return try await finish(response, operation, payload, context, cache.recoveryGeneration())
    }

    private func discardOriginal(_ operation: PendingSyncOperationSnapshot) async -> PendingSyncOperationSendResult {
        await cache.discardUnsent(
            ownerUserID: operation.ownerUserID, subjectID: ThreadChatSubject.couple.id,
            clientOperationID: operation.operation.id
        )
        LocalStoreChanges.post(.threadChat, ownerUserID: operation.ownerUserID)
        return .succeeded
    }

    private func finish(
        _ declined: DeclinedCallReply, _ operation: PendingSyncOperationSnapshot, _ payload: DeclineCallReplyPayload,
        _ context: SyncContext, _ generation: Int
    ) async throws -> PendingSyncOperationSendResult {
        guard let messageID = declined.replyMessageID else {
            if PaeoniaEncryption.pendingIdentity != nil {
                guard await recoverUnconfirmed(operation, context: context) else { throw DeliveryUnconfirmed() }
            } else {
                await markFailed(operation)
            }
            return .terminalFailure("The couple has no access, so the reply was refused")
        }
        guard messageID == operation.operation.id else { throw ContentProtectionError.staleRevision }
        let takenBack = try await pendingDeletion(operation, context)
        let send = ThreadChatConfirmedSend(
            subject: .couple, coupleID: payload.coupleID, clientOperationID: operation.operation.id,
            threadID: declined.threadID, messageID: messageID, body: takenBack ? "" : payload.body,
            senderUserID: operation.ownerUserID, createdAt: operation.operation.localCreatedAt
        )
        try await cache.confirmDecline(
            send, pending: payload.sendingCopy(operation: operation.operation, senderUserID: operation.ownerUserID),
            takenBack: takenBack, since: generation
        )
        LocalStoreChanges.post(.threadChat, ownerUserID: operation.ownerUserID)
        return .succeeded
    }

    func isTakenBack(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        (try? await pendingDeletion(operation, context)) == true
    }

    /// A live result can give the callee an id to delete before this send gets its reply.
    /// On this one route the operation id and the final message id are the same.
    private func pendingDeletion(
        _ operation: PendingSyncOperationSnapshot, _ context: SyncContext
    ) async throws -> Bool {
        guard let deletes = try? await context.pendingOperationStore.operationsForMediaRetention(
            ownerUserID: operation.ownerUserID, kind: .deleteThreadMessage
        ) else { throw ContentProtectionError.staleRevision }
        for deletion in deletes {
            guard let data = deletion.requestData,
                  let payload = try? JSONDecoder().decode(DeleteChatMessagePayload.self, from: data)
            else { throw ContentProtectionError.staleRevision }
            guard payload.target == .sentBy(operationID: operation.operation.id) ||
                payload.target == .message(operation.operation.id) else { continue }
            guard deletion.ownerUserID == operation.ownerUserID, payload.subjectID == ThreadChatSubject.couple.id,
                  deletion.coupleID == nil || deletion.coupleID == context.session.activeCoupleID
            else { throw ContentProtectionError.staleRevision }
            return true
        }
        return false
    }

    nonisolated var showsGivenUpWrites: Bool { true }

    func recoverUnconfirmed(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        await recoverChatMessage(operation, context: context, in: cache)
    }

    func gaveUp(on operation: PendingSyncOperationSnapshot, context _: SyncContext) async {
        await markFailed(operation)
    }

    /// Shows the reply as not sent in "Just us", where the person can send it again.
    private func markFailed(_ operation: PendingSyncOperationSnapshot) async {
        await cache.markFailed(ownerUserID: operation.ownerUserID, clientOperationID: operation.operation.id)
        LocalStoreChanges.post(.threadChat, ownerUserID: operation.ownerUserID)
    }

    /// The server's refusals that sending again cannot fix. The Convex client puts the server's
    /// message in the error's description. Anything else, such as a lost connection, is retried.
    private nonisolated static func isPermanent(_ error: any Error) -> Bool {
        let description = String(describing: error).lowercased()
        return [
            "only the callee can",
            "live call access is required",
            "call_not_live",
            "thread message body is too long",
            "client operation replay mismatch",
            "a reply needs a client operation id"
        ].contains { description.contains($0) }
    }
}

private extension ThreadChatCaching {
    /// Keep the call reference when a recovered row is the first local copy. If a delete
    /// is waiting, retain just the confirmed id it needs and never publish the old body.
    func confirmDecline(
        _ send: ThreadChatConfirmedSend, pending: ThreadChatMessage, takenBack: Bool, since generation: Int
    ) throws {
        let owner = send.senderUserID
        guard !Task.isCancelled, generation == recoveryGeneration() else { throw ContentProtectionError.revoked }
        let chats = summaries(ownerUserID: owner)
        guard chats.allSatisfy({ summary in
            if summary.subject != .couple && summary.threadID != send.threadID { return true }
            return summary.subject == .couple && summary.coupleID == send.coupleID && summary.threadID == send.threadID
        }) else { throw ContentProtectionError.staleRevision }
        let linked = messages(ownerUserID: owner, subjectID: pending.subjectID).filter {
            $0.id == pending.id || $0.clientOperationID == send.clientOperationID
        }
        guard linked.count <= 1, linked.allSatisfy({ row in
            row.id == send.messageID && row.senderUserID == owner &&
                (row.threadID == nil || row.threadID == send.threadID) &&
                (row.clientOperationID == nil || row.clientOperationID == send.clientOperationID) &&
                (!row.isUnsent || row.body == pending.body)
        }) else { throw ContentProtectionError.staleRevision }
        if !takenBack, linked.isEmpty { append(pending, ownerUserID: owner) }
        confirm(send, ownerUserID: owner)
        if takenBack {
            markDeleted(ownerUserID: owner, subjectID: pending.subjectID, messageID: send.messageID, at: Date())
        }
    }
}
