import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct ChatReceiptReconciliationTests {
    @Test func lostFirstReplyRestoresTheThreadAndUnblocksTheNextQueuedMessage() async throws {
        let fixture = ChatTestFixture()
        let first = fixture.operationProvider.makeOperation()
        let next = fixture.operationProvider.makeOperation()
        let context = chatSyncContext(ownerUserID: fixture.ownerUserID, pendingStore: fixture.pendingStore)
        let create = try fixture.createSnapshot(first, body: "On the train")
        let followUp = try fixture.sendSnapshot(next, body: "Arriving soon", threadID: nil)
        await fixture.appendSending(first, body: "On the train")
        await fixture.appendSending(next, body: "Arriving soon")
        let before = try await fixture.sendHandler().send(followUp, context: context)
        #expect(before == .retry(after: nil))

        let bytes = try JSONSerialization.data(withJSONObject: [
            "committed": true, "thread_id": fixture.threadID.uuidString, "message_id": first.id.uuidString,
            "media_asset_ids": [String](),
        ])
        let receipt = try JSONDecoder().decode(OperationAcknowledgment.self, from: bytes)
        let recorder = ChatChangeRecorder(ownerUserID: fixture.ownerUserID)
        defer { recorder.stop() }
        let result = try await fixture.createHandler().reconcile(receipt, for: create, context: context)

        #expect(result == .succeeded)
        let changes = recorder.count
        #expect(await waitUntil { changes.value == 1 })
        let rows = await fixture.cachedMessages()
        #expect(rows.map(\.delivery) == [.sent, .sending])
        #expect(rows.first?.threadID == fixture.threadID)
        #expect(rows.first?.revisionForEditing == first.id)
        #expect(rows.last?.clientOperationID == next.id)
        let summaries = await fixture.cache.summaries(ownerUserID: fixture.ownerUserID)
        #expect(summaries.map(\.threadID) == [fixture.threadID])
        #expect(summaries.first?.lastMessageID == first.id)
        #expect(summaries.first?.lastMessageBody == "On the train")
        #expect(await fixture.gateway.createCallCount == 0)

        let after = try await fixture.sendHandler().send(followUp, context: context)
        #expect(after == .succeeded)
        #expect(await fixture.gateway.sendCallCount == 1)
        #expect(await fixture.cachedMessages().map(\.delivery) == [.sent, .sent])
    }

    private func attachments(_ bytes: [UInt8], in fixture: ChatTestFixture) -> ThreadChatAttachmentsPayload {
        let items = bytes.map { byte in
            ThreadChatAttachmentsPayload.Item(
                kind: .photo, local: .bytes(Data([byte])), width: 1, height: 1,
                reserveOperation: fixture.operationProvider.makeOperation(),
                finalizeOperation: fixture.operationProvider.makeOperation()
            )
        }
        return ThreadChatAttachmentsPayload(messageID: fixture.messageID, items: items)
    }

    @Test func aRecoveredViewOnceSendKeepsTheAssignedAssetAndForgetsTheLocalBytes() async throws {
        let fixture = ChatTestFixture()
        let operation = fixture.operationProvider.makeOperation()
        let attachments = attachments([1], in: fixture)
        var payload = fixture.sendPayload(body: "", threadID: fixture.threadID)
        payload.attachments = attachments
        payload.viewOnce = true
        let snapshot = chatPendingSnapshot(
            ownerUserID: fixture.ownerUserID, operation: operation, kind: .sendThreadMessage,
            payload: try JSONEncoder().encode(payload)
        )
        let pending = ThreadChatMessage(
            id: operation.id, threadID: fixture.threadID, subjectID: fixture.question.questionID,
            senderUserID: fixture.ownerUserID, body: "", createdAt: operation.localCreatedAt,
            clientOperationID: operation.id, delivery: .sending, attachments: attachments.pendingAttachments,
            viewOnce: .unopened
        )
        await fixture.cache.append(pending, ownerUserID: fixture.ownerUserID)
        let asset = UUID()
        let receipt = OperationAcknowledgment(
            committed: true, threadID: fixture.threadID, messageID: fixture.messageID, mediaAssetIDs: [asset]
        )
        let context = chatSyncContext(ownerUserID: fixture.ownerUserID)
        for _ in 0..<2 {
            let result = try await fixture.sendHandler().reconcile(receipt, for: snapshot, context: context)
            #expect(result == .succeeded)
        }

        let messages = await fixture.cachedMessages()
        #expect(messages.map(\.id) == [fixture.messageID])
        let confirmed = try #require(messages.first)
        #expect(confirmed.clientOperationID == operation.id)
        #expect(confirmed.delivery == .sent)
        #expect(confirmed.viewOnce == .unopened)
        #expect(confirmed.mediaAssetIDs == [asset])
        #expect(confirmed.attachments?.first?.local == nil)
        #expect(await fixture.gateway.sendCallCount == 0)
    }

    @Test func mismatchedMessageThreadOrMediaCannotConfirmThePendingCopy() async throws {
        let fixture = ChatTestFixture()
        let operation = fixture.operationProvider.makeOperation()
        await fixture.appendSending(operation, body: "Waiting", threadID: fixture.threadID)
        let snapshot = try fixture.sendSnapshot(operation, body: "Waiting", threadID: fixture.threadID)
        let context = chatSyncContext(ownerUserID: fixture.ownerUserID)
        let before = await fixture.cachedMessages()
        let receipts = [
            OperationAcknowledgment(committed: true, threadID: fixture.threadID, messageID: UUID(), mediaAssetIDs: []),
            OperationAcknowledgment(committed: true, threadID: UUID(), messageID: operation.id, mediaAssetIDs: []),
            OperationAcknowledgment(
                committed: true, threadID: fixture.threadID, messageID: operation.id, mediaAssetIDs: [UUID()]
            ),
            OperationAcknowledgment(committed: true, threadID: fixture.threadID, messageID: operation.id),
        ]
        for receipt in receipts {
            await #expect(throws: ContentProtectionError.staleRevision) {
                try await fixture.sendHandler().reconcile(receipt, for: snapshot, context: context)
            }
        }
        let first = try fixture.createSnapshot(operation, body: "Waiting")
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await fixture.createHandler().reconcile(receipts[0], for: first, context: context)
        }
        #expect(await fixture.cachedMessages() == before)
        #expect(await fixture.cache.summaries(ownerUserID: fixture.ownerUserID).isEmpty)
    }

    @Test func twoUploadsNeedTheirReservedMessageAndDistinctAssetIDsInOrder() async throws {
        let fixture = ChatTestFixture()
        let operation = fixture.operationProvider.makeOperation()
        let photos = attachments([1, 2], in: fixture)
        var payload = fixture.createPayload(body: "Two pictures")
        payload.attachments = photos
        let create = chatPendingSnapshot(
            ownerUserID: fixture.ownerUserID, operation: operation, kind: .createChatThreadWithMessage,
            payload: try JSONEncoder().encode(payload)
        )
        let pending = ThreadChatMessage(
            id: operation.id, threadID: nil, subjectID: fixture.question.questionID, senderUserID: fixture.ownerUserID,
            body: payload.body, createdAt: operation.localCreatedAt, clientOperationID: operation.id,
            delivery: .sending, attachments: photos.pendingAttachments
        )
        await fixture.cache.append(pending, ownerUserID: fixture.ownerUserID)
        let context = chatSyncContext(ownerUserID: fixture.ownerUserID)
        let assets = [UUID(), UUID()]
        let receipt = OperationAcknowledgment(
            committed: true, threadID: fixture.threadID, messageID: fixture.messageID, mediaAssetIDs: assets
        )
        var wrongMessage = receipt
        wrongMessage.messageID = operation.id
        var repeatedAsset = receipt
        repeatedAsset.mediaAssetIDs = [assets[0], assets[0]]
        for invalid in [wrongMessage, repeatedAsset] {
            await #expect(throws: ContentProtectionError.staleRevision) {
                try await fixture.createHandler().reconcile(invalid, for: create, context: context)
            }
        }
        #expect(await fixture.cachedMessages() == [pending])
        let result = try await fixture.createHandler().reconcile(receipt, for: create, context: context)
        #expect(result == .succeeded)
        let saved = await fixture.cachedMessages()
        #expect(saved.map(\.id) == [fixture.messageID])
        #expect(saved.first?.mediaAssetIDs == assets)
    }

    @Test(arguments: [false, true])
    func anUnavailableMessageOnlyClearsItsOwnUnsentBubble(first: Bool) async throws {
        let fixture = ChatTestFixture()
        let lost = fixture.operationProvider.makeOperation()
        let other = fixture.operationProvider.makeOperation()
        let context = chatSyncContext(ownerUserID: fixture.ownerUserID)
        await fixture.appendSending(lost, body: "Removed")
        await fixture.appendSending(other, body: "Later")
        let receipt = OperationAcknowledgment(committed: true, unavailable: true)
        let result: PendingSyncOperationSendResult
        if first {
            result = try await fixture.createHandler().reconcile(
                receipt, for: fixture.createSnapshot(lost, body: "Removed"), context: context
            )
        } else {
            result = try await fixture.sendHandler().reconcile(
                receipt, for: fixture.sendSnapshot(lost, body: "Removed", threadID: fixture.threadID), context: context
            )
        }
        #expect(result == .succeeded)
        let messages = await fixture.cachedMessages()
        #expect(messages.map(\.body) == ["Later"])
        #expect(messages.first?.delivery == .sending)
        #expect(messages.first?.clientOperationID == other.id)
        #expect(await fixture.cache.summaries(ownerUserID: fixture.ownerUserID).isEmpty)
    }

    @Test func aLateSendUpdatesItsBubbleWithoutReplacingANewerPreview() async throws {
        let fixture = ChatTestFixture()
        let operation = fixture.operationProvider.makeOperation()
        let snapshot = try fixture.sendSnapshot(operation, body: "Earlier", threadID: fixture.threadID)
        await fixture.appendSending(operation, body: "Earlier", threadID: fixture.threadID)
        let newer = fixture.summary
        let date = try #require(newer.lastMessageAt)
        try #require(date > operation.localCreatedAt)
        await fixture.cache.saveSummaries([newer], ownerUserID: fixture.ownerUserID)
        let receipt = OperationAcknowledgment(
            committed: true, threadID: fixture.threadID, messageID: operation.id, mediaAssetIDs: []
        )

        let result = try await fixture.sendHandler().reconcile(
            receipt, for: snapshot, context: chatSyncContext(ownerUserID: fixture.ownerUserID)
        )

        #expect(result == .succeeded)
        #expect(await fixture.cachedMessages().first?.delivery == .sent)
        #expect(await fixture.cache.summaries(ownerUserID: fixture.ownerUserID) == [newer])
        #expect(await fixture.gateway.sendCallCount == 0)
    }

    @Test(arguments: [false, true])
    func theLiveEditOrDeletionWinsOverAnEarlierReceipt(deleted: Bool) async throws {
        let fixture = ChatTestFixture()
        let operation = fixture.operationProvider.makeOperation()
        let snapshot = try fixture.sendSnapshot(operation, body: "Original", threadID: fixture.threadID)
        await fixture.appendSending(operation, body: "Original", threadID: fixture.threadID)
        let receipt = OperationAcknowledgment(
            committed: true, threadID: fixture.threadID, messageID: operation.id, mediaAssetIDs: []
        )
        let changed = operation.localCreatedAt.addingTimeInterval(10)
        let current = ThreadChatMessage(
            id: operation.id, threadID: fixture.threadID, subjectID: fixture.question.questionID,
            senderUserID: fixture.ownerUserID, body: deleted ? "" : "Edited", createdAt: operation.localCreatedAt,
            clientOperationID: operation.id, delivery: .sent, editedAt: deleted ? nil : changed,
            bodyRevision: UUID(), deletedAt: deleted ? changed : nil
        )
        await fixture.cache.saveMessages([current], ownerUserID: fixture.ownerUserID, subjectID: current.subjectID)

        let result = try await fixture.sendHandler().reconcile(
            receipt, for: snapshot, context: chatSyncContext(ownerUserID: fixture.ownerUserID)
        )

        #expect(result == .succeeded)
        #expect(await fixture.cachedMessages() == [current])
        let summaries = await fixture.cache.summaries(ownerUserID: fixture.ownerUserID)
        #expect(!summaries.contains { $0.lastMessageBody == "Original" })
    }
}
