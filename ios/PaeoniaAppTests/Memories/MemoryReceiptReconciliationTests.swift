import Foundation
import Testing
@testable import PaeoniaApp

struct MemoryReceiptReconciliationTests {
    private let fixture = MemoryPendingOperationHandlerTests()
    private let store = InMemoryMemoryRecordRepository()
    private let pending = InMemoryPendingSyncOperationRepository()
    private var service: MemoryDataService { MemoryDataService(memoryStore: store, pendingOperationStore: pending) }
    private var context: SyncContext { fixture.context(pendingStore: pending) }

    private func queueCreate() async throws -> PendingSyncOperationSnapshot {
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        _ = try await service.createMemory(
            ownerUserID: fixture.ownerUserID, coupleID: fixture.coupleID, memoryID: fixture.memoryID,
            title: "Weekend", memoryDate: "2026-06-30", noteBody: "Rain", operation: operation
        )
        try await pending.markSending(clientOperationID: operation.id, at: Date())
        return try #require(try await pending.inFlightOperations(
            ownerUserID: fixture.ownerUserID, kind: .createMemory
        ).first)
    }

    private func local() async throws -> MemoryRecord? {
        try await store.load(ownerUserID: fixture.ownerUserID, memoryID: fixture.memoryID)
    }

    @Test func aLostCreateReplyLoadsTheLatestRowWithoutCreatingItAgain() async throws {
        let create = try await queueCreate()
        let gateway = ScriptedMemoryGateway(rows: [fixture.serverRow(title: "Changed together", revision: 3)])
        let handler = CreateMemoryPendingOperationHandler(gateway: gateway, memoryStore: store)
        let receipt = OperationAcknowledgment(committed: true, memoryID: fixture.memoryID)
        let result = try await handler.reconcile(receipt, for: create, context: context)

        #expect(result == .succeeded)
        let saved = try #require(try await local())
        #expect(saved.snapshot.title == "Changed together")
        #expect(saved.snapshot.revision == 3)
        #expect(saved.syncStatus == .clean)
        #expect(saved.pendingOperationID == nil)
        #expect(await gateway.creates.isEmpty)
    }

    @Test func anUnavailableCreationDiscardsItsOptimisticCopyEvenWhenNoRemoteRowRemains() async throws {
        let create = try await queueCreate()
        let gateway = ScriptedMemoryGateway(rows: [])
        let handler = CreateMemoryPendingOperationHandler(gateway: gateway, memoryStore: store)
        let receipt = OperationAcknowledgment(committed: true, unavailable: true)
        try #require(try await local()?.pendingOperationID == create.operation.id)

        let result = try await handler.reconcile(receipt, for: create, context: context)

        #expect(result == .succeeded)
        #expect(try await local() == nil)
        #expect(await gateway.creates.isEmpty)
    }

    @Test(arguments: [false, true], [false, true])
    func aLaterEditOrDeleteStaysQueuedWhenTheCreationSettles(deleting: Bool, removed: Bool) async throws {
        let create = try await queueCreate()
        let edit = SyncClientOperation(clientID: create.operation.clientID, clientSequence: 2)
        let newer: MemoryRecord
        if deleting {
            newer = try await service.hideMemory(
                ownerUserID: fixture.ownerUserID, memoryID: fixture.memoryID, expectedRevision: 1, operation: edit
            )
        } else {
            newer = try await service.updateMemory(
                ownerUserID: fixture.ownerUserID, memoryID: fixture.memoryID, expectedRevision: 1,
                title: "Weekend by the sea", memoryDate: "2026-07-01", operation: edit
            )
        }
        let gateway = ScriptedMemoryGateway(rows: removed ? [] : [fixture.serverRow(title: "Weekend", revision: 1)])
        let handler = CreateMemoryPendingOperationHandler(gateway: gateway, memoryStore: store)
        let receipt = removed
            ? OperationAcknowledgment(committed: true, unavailable: true)
            : OperationAcknowledgment(committed: true, memoryID: fixture.memoryID)

        let result = try await handler.reconcile(receipt, for: create, context: context)

        #expect(result == .succeeded)
        #expect(try await local() == newer)
        let queued = try await pending.inFlightOperations(
            ownerUserID: fixture.ownerUserID, kind: deleting ? .hideMemory : .updateMemory
        )
        #expect(queued.map(\.operation.id) == [edit.id])
        #expect(await gateway.updates.isEmpty)
        #expect(await gateway.hides.isEmpty)
    }

    @Test(arguments: [false, true])
    func aWriteQueuedDuringTheServerReadWinsOverTheCreateReceipt(deleting: Bool) async throws {
        let pair = MemoryVisitJoinTests()
        let phone = try await pair.phoneWithWaitingMemory()
        let create = try #require(try await phone.queued(.createMemory).first)
        let server = VisitJoinServer(
            me: pair.me, partner: pair.partner, coupleID: pair.coupleID, joinedID: pair.waitingID, visitID: pair.visitID
        )
        let handler = CreateMemoryPendingOperationHandler(gateway: server, memoryStore: phone.store)
        let (owner, memory, service) = (pair.me, pair.waitingID, phone.service)
        let edit = phone.nextOperation()
        await server.runDuringNextLoad {
            if deleting {
                _ = try await service.hideMemory(
                    ownerUserID: owner, memoryID: memory, expectedRevision: 1, operation: edit
                )
            } else {
                _ = try await service.updateMemory(
                    ownerUserID: owner, memoryID: memory, expectedRevision: 1, title: "New caption",
                    memoryDate: "2026-06-30", operation: edit
                )
            }
        }

        let receipt = OperationAcknowledgment(committed: true, memoryID: memory)
        let result = try await handler.reconcile(receipt, for: create, context: phone.context)

        #expect(result == .succeeded)
        let saved = try #require(try await phone.store.load(ownerUserID: owner, memoryID: memory))
        #expect(saved.pendingOperationID == edit.id)
        #expect(saved.syncStatus == (deleting ? .pendingDelete : .dirty))
        if deleting {
            #expect(!saved.snapshot.isVisible)
        } else {
            #expect(saved.snapshot.title == "New caption")
        }
    }

    @Test func aRegularMemoryNeverMovesToAnUnrelatedServerID() async throws {
        let create = try await queueCreate()
        let before = try #require(try await local())
        let otherID = UUID()
        let other = MemoryRemoteRow.fixture(
            ownerUserID: fixture.ownerUserID, memoryID: otherID, coupleID: fixture.coupleID,
            title: "Different memory", syncUpdatedAt: Date()
        )
        let handler = CreateMemoryPendingOperationHandler(
            gateway: ScriptedMemoryGateway(rows: [other]), memoryStore: store
        )
        for receipt in [
            OperationAcknowledgment(committed: true, memoryID: otherID),
            OperationAcknowledgment(committed: true),
            OperationAcknowledgment(committed: false, memoryID: fixture.memoryID),
            OperationAcknowledgment(committed: true, unavailable: true, memoryID: fixture.memoryID),
        ] {
            await #expect(throws: ContentProtectionError.staleRevision) {
                try await handler.reconcile(receipt, for: create, context: context)
            }
        }
        #expect(try await local() == before)
        #expect(try await store.load(ownerUserID: fixture.ownerUserID, memoryID: otherID) == nil)
    }

    @Test func aRepeatedVisitReceiptMovesTheLaterNoteAndCommentOnce() async throws {
        let pair = MemoryVisitJoinTests()
        let phone = try await pair.phoneWithWaitingMemory()
        let create = try #require(try await phone.queued(.createMemory).first)
        let data = try #require(create.requestData)
        let payload = try JSONDecoder().decode(CreateMemoryOperationPayload.self, from: data)
        let joined = try await phone.server.createMemory(payload, operation: create.operation)
        _ = try await phone.service.upsertMemoryNote(
            ownerUserID: pair.me, memoryID: pair.waitingID, expectedRevision: nil, body: "Rain all week",
            operation: phone.nextOperation()
        )
        let comment = CreateChatThreadPayload(subject: .memory(pair.waitingID), coupleID: pair.coupleID, body: "Photo?")
        let write = phone.nextOperation()
        try await phone.pending.enqueue(PendingSyncOperationRequest(
            ownerUserID: pair.me, operation: write, operationKind: .createChatThreadWithMessage,
            idempotencyScope: "thread-chat:\(pair.waitingID.encryptionID)",
            requestData: try JSONEncoder().encode(comment)
        ))
        let receipt = OperationAcknowledgment(committed: true, memoryID: joined)

        for _ in 0..<2 {
            let result = try await phone.createHandler.reconcile(receipt, for: create, context: phone.context)
            #expect(result == .succeeded)
        }

        #expect(try await phone.store.load(ownerUserID: pair.me, memoryID: pair.waitingID) == nil)
        let saved = try #require(try await phone.store.load(ownerUserID: pair.me, memoryID: pair.joinedID))
        #expect(saved.snapshot.title == "Trip")
        #expect(saved.snapshot.ownNote?.body == "Bergen\n\nRain all week")
        #expect(saved.snapshot.partnerNote?.body == "Partner's note")
        #expect(try await phone.queued(.upsertMemoryNote).count == 1)
        let comments = try await phone.queued(.createChatThreadWithMessage)
        #expect(comments.count == 1)
        let moved = try #require(comments.first)
        #expect(moved.operation.id != write.id)
        #expect(moved.operation.localCreatedAt == write.localCreatedAt)
        let decoded = try JSONDecoder().decode(CreateChatThreadPayload.self, from: try #require(moved.requestData))
        #expect(decoded.subject == .memory(pair.joinedID))
        #expect(decoded.body == comment.body)
    }

    @Test(arguments: [false, true])
    func anotherVisitOrCoupleCannotClaimTheWaitingMemory(changedCouple: Bool) async throws {
        let pair = MemoryVisitJoinTests()
        let phone = try await pair.phoneWithWaitingMemory()
        let create = try #require(try await phone.queued(.createMemory).first)
        var row = MemoryRemoteRow.fixture(
            ownerUserID: pair.partner, memoryID: pair.joinedID, coupleID: changedCouple ? UUID() : pair.coupleID,
            title: "Other trip", syncUpdatedAt: Date()
        )
        row.visitID = changedCouple ? pair.visitID : UUID()
        let handler = CreateMemoryPendingOperationHandler(
            gateway: ScriptedMemoryGateway(rows: [row]), memoryStore: phone.store
        )
        let receipt = OperationAcknowledgment(committed: true, memoryID: pair.joinedID)
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await handler.reconcile(receipt, for: create, context: phone.context)
        }
        let original = try await phone.store.load(ownerUserID: pair.me, memoryID: pair.waitingID)
        #expect(original?.pendingOperationID == create.operation.id)
        #expect(try await phone.store.load(ownerUserID: pair.me, memoryID: pair.joinedID) == nil)
        #expect(try await phone.queued(.upsertMemoryNote).isEmpty)
    }

    @Test func aCallPhotoJoinsOnlyAfterTheServerLinksTheOwnersOriginalAsset() async throws {
        let pair = MemoryVisitJoinTests()
        let phone = try await pair.phoneWithWaitingCallPhoto(ownNoteOnJoined: "Morning walk")
        let create = try #require(try await phone.queued(.createMemory).first)
        let receipt = OperationAcknowledgment(committed: true, memoryID: pair.joinedID)
        let anotherOwner = VisitJoinServer(
            me: pair.me, partner: pair.partner, coupleID: pair.coupleID, joinedID: pair.joinedID, visitID: pair.visitID
        )
        await anotherOwner.seedPartner(photo: pair.myPhoto)
        let changedOwner = CreateMemoryPendingOperationHandler(gateway: anotherOwner, memoryStore: phone.store)
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await changedOwner.reconcile(receipt, for: create, context: phone.context)
        }
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await phone.createHandler.reconcile(receipt, for: create, context: phone.context)
        }
        #expect(try await phone.store.load(ownerUserID: pair.me, memoryID: pair.waitingID) != nil)
        let data = try #require(create.requestData)
        let payload = try JSONDecoder().decode(CreateMemoryOperationPayload.self, from: data)
        _ = try await phone.server.createMemory(payload, operation: create.operation)

        let result = try await phone.createHandler.reconcile(receipt, for: create, context: phone.context)

        #expect(result == .succeeded)
        let saved = try #require(try await phone.store.load(ownerUserID: pair.me, memoryID: pair.joinedID))
        #expect(saved.snapshot.ownNote?.body == "Morning walk")
        #expect(saved.snapshot.media.filter(\.isVisible).map(\.mediaAssetID).contains(pair.myPhoto))
        #expect(try await phone.store.load(ownerUserID: pair.me, memoryID: pair.waitingID) == nil)
    }
}
