import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct ChatUnconfirmedDeliveryTests {
    private let fixture = ChatTestFixture()
    private let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
    private let callID = UUID()
    private let answerID = UUID()
    private var owner: UUID { fixture.ownerUserID }
    private var couple: UUID { fixture.question.coupleID }
    private var question: UUID { fixture.question.questionID }
    private var context: SyncContext {
        SyncContext(session: SyncSession(userID: owner, activeCoupleID: couple),
                    reason: .localChange, pendingOperationStore: fixture.pendingStore)
    }

    private func queued(_ kind: SyncPendingOperationKind, _ payload: some Encodable) throws
        -> PendingSyncOperationSnapshot {
        chatPendingSnapshot(
            ownerUserID: owner, operation: fixture.operationProvider.makeOperation(),
            kind: kind, payload: try JSONEncoder().encode(payload)
        )
    }

    private func cases(in cache: any ThreadChatCaching) throws
        -> [(any PendingSyncOperationHandling, PendingSyncOperationSnapshot)] {
        var create = fixture.createPayload(body: "First")
        create.replyToAnswerID = answerID
        let send = fixture.sendPayload(body: "Second", threadID: fixture.threadID)
        let decline = DeclineCallReplyPayload(callID: callID, coupleID: couple, body: "I will call later")
        return [
            (CreateChatThreadOperationHandler(gateway: fixture.gateway, cache: cache),
             try queued(.createChatThreadWithMessage, create)),
            (SendChatMessageOperationHandler(gateway: fixture.gateway, cache: cache),
             try queued(.sendThreadMessage, send)),
            (DeclineCallReplyOperationHandler(cache: cache), try queued(.declineCallWithReply, decline))
        ]
    }

    private func recover(
        _ handler: any PendingSyncOperationHandling, _ pending: PendingSyncOperationSnapshot,
        signedInAs user: UUID? = nil, in relationship: UUID? = nil
    ) async -> Bool {
        let identity = EncryptionIdentity(
            userID: user ?? owner, deviceID: UUID(), coupleID: relationship ?? couple,
            partnerID: fixture.partnerUserID, epochID: UUID()
        )
        return await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            await handler.recoverUnconfirmed(pending, context: context)
        }
    }

    @Test func missingRowsSurviveRelaunchWithTheOriginalRepliesAndNeverReplaceANewerPreview() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        await cache.saveSummaries([fixture.summary], ownerUserID: owner)
        for (handler, pending) in try cases(in: cache) {
            #expect(await recover(handler, pending))
            #expect(await recover(handler, pending))
        }
        let reopened = FileThreadChatCache(directoryURL: directory)
        let messages = await reopened.messages(ownerUserID: owner, subjectID: question)
        #expect(messages.map(\.body) == ["First", "Second"])
        #expect(messages.map(\.delivery) == [.failed, .failed])
        #expect(messages.first?.replyTo == .answer(answerID))
        #expect(messages.last?.threadID == fixture.threadID)
        let replies = await reopened.messages(ownerUserID: owner, subjectID: ThreadChatSubject.couple.id)
        #expect(replies.map(\.delivery) == [.failed])
        #expect(replies.first?.body == "I will call later")
        #expect(replies.first?.replyTo == .message(callID))
        #expect(await reopened.summaries(ownerUserID: owner) == [fixture.summary])
    }

    @Test func lateFailureKeepsTheLiveEditForAllThreeHandlers() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        for (handler, pending) in try cases(in: cache) {
            let subject = pending.operationKind == .declineCallWithReply ? ThreadChatSubject.couple.id : question
            let edited = ThreadChatMessage(
                id: pending.operation.id, threadID: fixture.threadID, subjectID: subject, senderUserID: owner,
                body: "Updated elsewhere", createdAt: pending.operation.localCreatedAt,
                clientOperationID: pending.operation.id, delivery: .sent,
                editedAt: Date(timeIntervalSince1970: 100), bodyRevision: UUID()
            )
            await cache.saveMessages([edited], ownerUserID: owner, subjectID: subject)
            await handler.gaveUp(on: pending, context: context)
            #expect(await recover(handler, pending))
            let reopened = FileThreadChatCache(directoryURL: directory)
            #expect(await reopened.messages(ownerUserID: owner, subjectID: subject) == [edited])
        }
    }

    @Test func aLateLiveConfirmationSupersedesTheFailedCopyEvenAfterTheQueueRetires() async throws {
        let pending = try fixture.sendSnapshot(
            fixture.operationProvider.makeOperation(), body: "Queued", threadID: fixture.threadID
        )
        await fixture.appendSending(pending.operation, body: "Queued", threadID: fixture.threadID)
        #expect(await recover(fixture.sendHandler(), pending))
        let failed = await fixture.cachedMessages()
        #expect(failed.map(\.delivery) == [.failed])
        let live = ThreadChatMessage(
            id: pending.operation.id, threadID: fixture.threadID, subjectID: question, senderUserID: owner,
            body: "Updated elsewhere", createdAt: .now, clientOperationID: nil, delivery: .sent, bodyRevision: UUID()
        )
        var unlinked = live
        unlinked.bodyRevision = nil
        #expect(ThreadChatMessage.visibleOrdered(remote: [unlinked], optimistic: failed) == failed)
        let elsewhere = ThreadChatMessage(
            id: pending.operation.id, threadID: UUID(), subjectID: question, senderUserID: owner,
            body: "Other destination", createdAt: .now, clientOperationID: pending.operation.id,
            delivery: .sent, bodyRevision: UUID()
        )
        #expect(ThreadChatMessage.visibleOrdered(remote: [elsewhere], optimistic: failed) == failed)
        let saved = await fixture.cache.saveLiveMessages(
            [live], ownerUserID: owner, subjectID: question, unlessPurgedSince: 0
        )
        #expect(saved)
        #expect(await fixture.cachedMessages() == [live])
        #expect(await recover(fixture.sendHandler(), pending))
        #expect(await fixture.cachedMessages() == [live])
    }

    @Test func aTakenBackSendAndADifferentDestinationCannotBeRecreated() async throws {
        let sends = try cases(in: fixture.cache)
        for (handler, pending) in sends {
            #expect(await !recover(handler, pending, signedInAs: UUID()))
            #expect(await !recover(handler, pending, in: UUID()))
            var other = pending
            other.coupleID = UUID()
            #expect(await !recover(handler, other))
            let subject = pending.operationKind == .declineCallWithReply ? ThreadChatSubject.couple.id : question
            let deletion = DeleteChatMessagePayload(
                subjectID: subject, target: .sentBy(operationID: pending.operation.id)
            )
            try await fixture.pendingStore.enqueue(PendingSyncOperationRequest(
                ownerUserID: owner, operation: fixture.operationProvider.makeOperation(),
                operationKind: .deleteThreadMessage, idempotencyScope: "delete",
                requestData: try JSONEncoder().encode(deletion), coupleID: couple
            ))
            // The write ends, because the deletion goes to the server on its own.
            #expect(await recover(handler, pending))
            #expect(await fixture.cache.messages(ownerUserID: owner, subjectID: subject).isEmpty)
        }
    }

    @Test func aPurgeOrDiscardWhileReadingDeletesInvalidatesRecovery() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let send = try fixture.sendSnapshot(fixture.operationProvider.makeOperation(), body: "Queued", threadID: nil)
        let content = try #require(PendingChatContent(send))
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
        let first = await cache.recoveryGeneration()
        await cache.discardUnsent(ownerUserID: owner, subjectID: question, clientOperationID: send.operation.id)
        #expect(await !cache.recoverMessage(content, since: first, token: token))
        let next = await cache.recoveryGeneration()
        await cache.clearAll()
        #expect(await !cache.recoverMessage(content, since: next, token: token))
        let last = await cache.recoveryGeneration()
        LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: owner)
        #expect(await !cache.recoverMessage(content, since: last, token: token))
        #expect(await cache.messages(ownerUserID: owner, subjectID: question).isEmpty)
    }

    @Test func corruptOrUnwritableStorageKeepsTheOnlyCopyInTheQueue() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data([1]).write(to: directory)
        let cache = FileThreadChatCache(directoryURL: directory)
        let (handler, pending) = try #require(try cases(in: cache).first)
        #expect(await !recover(handler, pending))
        #expect(await cache.messages(ownerUserID: owner, subjectID: question).isEmpty)
        try FileManager.default.removeItem(at: directory)
        let url = ThreadChatCacheFiles(directoryURL: directory).subjectURL(owner, question.uuidString)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let unreadable = Data([2, 3])
        try unreadable.write(to: url)
        #expect(await !recover(handler, pending))
        #expect(try Data(contentsOf: url) == unreadable)
    }

    @Test func aDifferentDraftOrUnavailableHistoryNeverRegainsTheQueuedBody() async throws {
        let pending = try fixture.sendSnapshot(
            fixture.operationProvider.makeOperation(), body: "Older", threadID: fixture.threadID
        )
        await fixture.appendSending(pending.operation, body: "New draft", threadID: fixture.threadID)
        #expect(await !recover(fixture.sendHandler(), pending))
        let drafts = await fixture.cachedMessages()
        #expect(drafts.map(\.body) == ["New draft"])
        #expect(drafts.first?.delivery == .sending)
        let hidden = ThreadChatMessage(
            id: pending.operation.id, threadID: fixture.threadID, subjectID: question, senderUserID: owner,
            body: "", createdAt: .now, clientOperationID: pending.operation.id, delivery: .sent,
            bodyRevision: pending.operation.id, unreadable: true
        )
        await fixture.cache.saveMessages([hidden], ownerUserID: owner, subjectID: question)
        #expect(await !recover(fixture.sendHandler(), pending))
        await fixture.sendHandler().gaveUp(on: pending, context: context)
        #expect(await fixture.cachedMessages() == [hidden])
    }

    @Test func aMissingRecordingBubbleCanBeRebuiltFromTheQueue() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        var payload = fixture.createPayload(body: "")
        payload.voice = ThreadChatVoicePayload(
            messageID: UUID(), data: Data([0, 1, 2]), durationMs: 500,
            reserveOperation: fixture.operationProvider.makeOperation(),
            finalizeOperation: fixture.operationProvider.makeOperation(), transcript: "A greeting"
        )
        let pending = try queued(.createChatThreadWithMessage, payload)
        let handler = CreateChatThreadOperationHandler(
            gateway: fixture.gateway, cache: FileThreadChatCache(directoryURL: directory)
        )
        #expect(await recover(handler, pending))
        let reopened = FileThreadChatCache(directoryURL: directory)
        let stored = await reopened.messages(ownerUserID: owner, subjectID: question)
        #expect(stored.first?.voice == payload.voice?.pendingVoice)
        #expect(stored.first?.id == payload.voice?.messageID)
        #expect(stored.first?.delivery == .failed)
    }

    @Test func missingAttachmentOrUncertainViewOnceStaysInTheOutbox() async throws {
        let reserve = fixture.operationProvider.makeOperation()
        let finish = fixture.operationProvider.makeOperation()
        var payload = fixture.sendPayload(body: "", threadID: fixture.threadID)
        let missing = ThreadChatAttachmentsPayload.Item(
            kind: .gif, local: .file(name: UUID().uuidString), width: 4, height: 4,
            reserveOperation: reserve, finalizeOperation: finish
        )
        payload.attachments = .init(messageID: UUID(), items: [missing])
        let absent = try queued(.sendThreadMessage, payload)
        #expect(await !recover(fixture.sendHandler(), absent))
        let photo = ThreadChatAttachmentsPayload.Item(
            kind: .photo, local: .bytes(Data([1, 2])), width: 4, height: 4,
            reserveOperation: reserve, finalizeOperation: finish, accessibilityText: "A bird"
        )
        payload.attachments = .init(messageID: UUID(), items: [photo])
        payload.viewOnce = true
        let one = try queued(.sendThreadMessage, payload)
        #expect(await !recover(fixture.sendHandler(), one))
        #expect(await fixture.cachedMessages().isEmpty)
        payload.viewOnce = false
        let regular = try queued(.sendThreadMessage, payload)
        #expect(await recover(fixture.sendHandler(), regular))
        let row = try #require(await fixture.cachedMessages().first)
        #expect(row.delivery == .failed)
        #expect(row.attachments == payload.attachments?.pendingAttachments)
    }
}

extension ChatUnconfirmedDeliveryTests {
    @Test(arguments: [false, true])
    func aRefusalAfterRelaunchKeepsTheMessageEvenIfTheBubbleWasNeverSaved(unwritable: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        if unwritable { try Data([1]).write(to: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let identity = EncryptionIdentity(
            userID: owner, deviceID: UUID(), coupleID: couple, partnerID: fixture.partnerUserID, epochID: UUID()
        )
        let operations = try cases(in: cache).prefix(2)
        for (_, pending) in operations {
            try await fixture.pendingStore.enqueue(.init(
                ownerUserID: owner, operation: pending.operation, operationKind: try #require(pending.operationKind),
                idempotencyScope: pending.idempotencyScope, requestData: pending.requestData, coupleID: couple
            ))
        }
        if unwritable {
            // The bubble shows, but the full disk kept it out of the file.
            let bubble = try #require(PendingChatContent(operations[1].1)).message
            await cache.append(bubble, ownerUserID: owner)
        }
        await fixture.gateway.setSendError(
            PaeoniaConvexError.server(code: "23514", message: "reply target is not available")
        )
        let drain = PendingSyncOperationDrainStream(handlers: operations.map { $0.0 }, access: .init { identity })
        try await drain.push(context: context)

        let reopened = FileThreadChatCache(directoryURL: directory)
        if unwritable {
            for (_, pending) in operations {
                let retained = try await fixture.pendingStore.operationsForMediaRetention(
                    ownerUserID: owner, kind: try #require(pending.operationKind)
                )
                #expect(retained?.first?.requestData == pending.requestData)
                #expect(retained?.first?.status == .unconfirmed)
            }
        } else {
            let messages = await reopened.messages(ownerUserID: owner, subjectID: question)
            #expect(messages.map(\.body) == ["First", "Second"])
            #expect(messages.map(\.delivery) == [.failed, .failed])
            #expect(messages.first?.replyTo == .answer(answerID))
        }
    }

    /// The person deletes it while the server is saying no.
    @Test func aRefusalNeverBringsBackAMessageThePersonDeleted() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let (handler, pending) = try cases(in: cache)[1]
        let deletion = PendingSyncOperationRequest(
            ownerUserID: owner, operation: fixture.operationProvider.makeOperation(),
            operationKind: .deleteThreadMessage, idempotencyScope: "delete:\(pending.operation.id)",
            requestData: try JSONEncoder().encode(DeleteChatMessagePayload(
                subjectID: question, target: .sentBy(operationID: pending.operation.id)
            )), coupleID: couple
        )
        let store = fixture.pendingStore
        await fixture.gateway.beforeNextSendReply { try await store.enqueue(deletion) }
        await fixture.gateway.setSendError(
            PaeoniaConvexError.server(code: "23514", message: "reply target is not available")
        )
        let identity = EncryptionIdentity(
            userID: owner, deviceID: UUID(), coupleID: couple, partnerID: fixture.partnerUserID, epochID: UUID()
        )
        let result = try await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            try await handler.send(pending, context: context)
        }
        #expect(result == .terminalFailure("Thread message was rejected"))
        #expect(await cache.messages(ownerUserID: owner, subjectID: question).isEmpty)
    }

    @Test func aMediaOnlyConfirmationUsesTheVerifiedOriginalOperation() async throws {
        var payload = fixture.sendPayload(body: "", threadID: fixture.threadID)
        let voice = ThreadChatVoicePayload(
            messageID: UUID(), data: Data([1, 2]), durationMs: 700,
            reserveOperation: fixture.operationProvider.makeOperation(),
            finalizeOperation: fixture.operationProvider.makeOperation()
        )
        payload.voice = voice
        let pending = try queued(.sendThreadMessage, payload)
        #expect(await recover(fixture.sendHandler(), pending))
        let failed = await fixture.cachedMessages()
        #expect(failed.map(\.delivery) == [.failed])
        let uploaded = UUID()
        func confirmation(_ operation: UUID?) -> ThreadChatMessage {
            ThreadChatMessage(
                id: voice.messageID, threadID: fixture.threadID, subjectID: question, senderUserID: owner,
                body: "", createdAt: pending.operation.localCreatedAt, clientOperationID: operation, delivery: .sent,
                voice: ThreadChatVoice(mediaAssetID: uploaded, durationMs: voice.durationMs)
            )
        }
        for other in [nil, UUID()] {
            #expect(ThreadChatMessage.visibleOrdered(remote: [confirmation(other)], optimistic: failed) == failed)
        }
        let verified = confirmation(pending.operation.id)
        #expect(verified.bodyRevision == nil)
        let changed = await fixture.cache.saveLiveMessages(
            [verified], ownerUserID: owner, subjectID: question, unlessPurgedSince: 0
        )
        #expect(changed)
        #expect(await recover(fixture.sendHandler(), pending))
        #expect(await fixture.cachedMessages() == [verified])
    }
}
