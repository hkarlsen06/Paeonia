import Foundation
import Testing
@testable import PaeoniaApp

struct OperationReceiptTests {
    @Test func modestClockSkewDoesNotHoldAnUntriedChange() {
        let operation = SyncClientOperation(
            clientID: UUID(), clientSequence: 1, localCreatedAt: Date.now.addingTimeInterval(600)
        )
        #expect(!operation.isFutureDated)
        #expect(!operation.outsideReceiptWindow)
    }

    @Test func serverRefusalForExcessiveClockSkewStopsTheDraftEvenIfThePhoneClockLooksRight() async throws {
        let edit = ReceiptEdit()
        let operation = try await edit.enqueue(createdAt: Date.now)
        let server = try MediaUploadStub(alice: edit.keys, bob: .inMemory()) { _, _ in
            Data(#"{"status":"error","errorData":{"code":"55P03","message":"operation time is ahead"}}"#.utf8)
        }
        let client = try server.makeClient()
        let handler = ReceiptSend(operationKind: edit.operationKind) {
            try await client.mutation("stories:set_note", args: [
                "p_text": "A queued change", "p_client_operation_id": operation.id.encryptionID
            ])
        }
        let drain = PendingSyncOperationDrainStream(handlers: [handler], access: edit.access)
        try await expectingClockWarnings(1, from: client) {
            try await drain.push(context: edit.context)
        }
        let stopped = try #require(try await edit.stored().first)
        #expect(stopped.status == .unconfirmed)
        #expect(stopped.nextRetryAt == nil)
        #expect(stopped.requestData != nil)
        try await drain.push(context: edit.context)
        #expect(server.requestLabels.count == 1)
    }

    @Test(arguments: [
        ("55P03", "operation time is ahead", 1),
        ("55P03", "client operation is already in progress", 0),
        ("42501", "operation time is ahead", 0)
    ])
    func onlyAnExplicitClockRefusalWarnsOnADirectWrite(code: String, message: String, warnings: Int) async throws {
        let edit = ReceiptEdit()
        edit.keys.install(edit.pair.session(for: edit.pair.alice))
        let server = try MediaUploadStub(alice: edit.keys, bob: .inMemory()) { _, _ in
            Data(#"{"status":"error","errorData":{"code":"\#(code)","message":"\#(message)"}}"#.utf8)
        }
        let client = try server.makeClient()
        let error = PaeoniaConvexError.server(code: code, message: message)
        await expectingClockWarnings(0, from: client) {
            await #expect(throws: error) {
                let _: OperationAcknowledgment = try await client.query("operationReceipts:was_committed")
            }
        }
        await expectingClockWarnings(warnings, from: client) {
            await #expect(throws: error) {
                try await client.mutation("stories:set_note", args: [
                    "p_text": "A direct change", "p_client_operation_id": UUID().encryptionID
                ])
            }
        }
    }

    private func expectingClockWarnings(
        _ count: Int, from client: PaeoniaConvexClient, during operation: () async throws -> Void
    ) async rethrows {
        try await confirmation(expectedCount: count) { warning in
            let observer = NotificationCenter.default.addObserver(
                forName: .paeoniaOperationTimeAhead, object: client, queue: nil
            ) { notification in
                #expect(notification.userInfo == nil)
                warning()
            }
            defer { NotificationCenter.default.removeObserver(observer) }
            try await operation()
        }
    }

    @Test func aRotationWithoutAReceiptKindKeepsTheChangeForReview() async throws {
        let edit = ReceiptEdit(operationKind: .setFavorite)
        _ = try await edit.enqueue(createdAt: Date.now)
        let handler = ReceiptSend(operationKind: edit.operationKind) {
            throw RotationRequired(previousEpoch: UUID())
        }
        let lookup: OperationReceiptLookup = { _, _, _ in
            Issue.record("A change without a receipt kind attempted a receipt lookup")
            return .init(committed: false)
        }
        let drain = PendingSyncOperationDrainStream(handlers: [handler], access: edit.access, receiptLookup: lookup)
        try await drain.push(context: edit.context)
        let copy = try #require(try await edit.stored().first)
        #expect(copy.status == .unconfirmed)
        #expect(copy.requestData != nil)
    }

    @Test func aFutureDraftWaitsBeforeItsFirstAttempt() async throws {
        let edit = ReceiptEdit()
        let operation = try await edit.enqueue(createdAt: Date.now.addingTimeInterval(40 * 86_400))
        let drain = edit.drain { _, _, _ in
            Issue.record("An untried draft has no delivery to confirm")
            return .init(committed: false)
        }
        for _ in 0..<2 { try await drain.push(context: edit.context) }
        let draft = try #require(try await edit.stored().first)
        #expect(draft.operation == operation)
        #expect(draft.lastFailureKind == .awaitingAccess)
        #expect(draft.attemptCount == 0)
        #expect(try await edit.store.discardUnsent(clientOperationID: operation.id))
    }

    @Test func aLegacyReceiptStopsTheEditAndKeepsItsPayload() async throws {
        let edit = ReceiptEdit()
        let queued = try await edit.interrupt()
        let server = try MediaUploadStub(alice: edit.keys, bob: .inMemory()) { _, _ in
            Data(#"{"status":"error","errorData":{"code":"42501","message":"operation receipt unavailable"}}"#.utf8)
        }
        let drain = edit.drain(try server.makeClient().acknowledgment)
        try await drain.push(context: edit.context)
        try await drain.push(context: edit.context)
        let saved = try #require(try await edit.stored().first)
        #expect(saved.status == .unconfirmed)
        #expect(saved.requestData == queued.requestData)
        #expect(saved.nextRetryAt == nil)
        #expect(server.requestLabels.count == 1)
    }

    @Test(arguments: [false, true])
    func aFutureStampCannotExtendTheReplayWindow(committed: Bool) async throws {
        let edit = ReceiptEdit()
        let queued = try await edit.interrupt(createdAt: Date.now.addingTimeInterval(40 * 86_400))
        let server = try MediaUploadStub(alice: edit.keys, bob: .inMemory()) { _, _ in
            Data(#"{"status":"success","value":{"committed":\#(committed)}}"#.utf8)
        }
        try await edit.drain(try server.makeClient().acknowledgment).push(context: edit.context)
        let remaining = try await edit.stored()
        if committed {
            #expect(remaining.isEmpty)
        } else {
            #expect(remaining.first?.status == .unconfirmed)
            #expect(remaining.first?.requestData == queued.requestData)
        }
    }

    @Test func anUncertainLookupWaitsForAccessEvenIfTheEditIsOld() async throws {
        let edit = ReceiptEdit()
        let queued = try await edit.interrupt()
        let temporary: [any Error] = [
            URLError(.timedOut), ContentProtectionError.locked, PaeoniaConvexError.notAuthenticated,
            PaeoniaConvexError.server(code: "42501", message: "verified encryption required"),
            PaeoniaConvexError.server(code: nil, message: "operation receipt unavailable")
        ]
        for error in temporary {
            try await edit.drain { _, _, _ in throw error }.push(context: edit.context)
            let waiting = try #require(try await edit.stored().first)
            #expect(waiting.status == .failedRetryable)
            #expect(waiting.lastFailureKind == .interrupted)
            #expect(waiting.attemptCount == queued.attemptCount)
        }
        try await edit.drain { _, _, _ in .init(committed: true) }.push(context: edit.context)
        #expect(try await edit.stored().isEmpty)
    }

    @Test func aLateRefusalCannotResolveAnEditForAnotherRelationship() async throws {
        let edit = ReceiptEdit()
        await #expect(throws: ContentProtectionError.revoked) {
            try await edit.resolve { _, _, _ in
                edit.keys.install(EncryptionFixture.Pair().session(for: edit.pair.alice))
                throw PaeoniaConvexError.server(code: "42501", message: "operation receipt unavailable")
            }
        }
    }

    @Test func anExpiredReceiptCannotResolveATakenBackEdit() async throws {
        let edit = ReceiptEdit()
        await #expect(throws: CancellationError.self) {
            try await edit.resolve { operation, _, _ in
                try await edit.store.markTerminalFailure(
                    clientOperationID: operation.id, errorDescription: "Taken back", at: .now
                )
                throw ContentProtectionError.expired
            }
        }
        #expect(try await edit.stored().isEmpty)
    }
}

private nonisolated struct ReceiptSend: PendingSyncOperationHandling {
    let operationKind: SyncPendingOperationKind
    let perform: @Sendable () async throws -> Void

    func send(
        _: PendingSyncOperationSnapshot, context _: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        try await perform()
        return .succeeded
    }
}

private nonisolated struct ReceiptEdit: PendingSyncOperationHandling {
    let pair = EncryptionFixture.Pair()
    let keys = PaeoniaEncryption.inMemory()
    let store = InMemoryPendingSyncOperationRepository()
    var operationKind = SyncPendingOperationKind.updateMemory
    var access: PendingSyncAccess { .init { try keys.requireOnlineIdentity() } }
    var context: SyncContext {
        SyncContext(
            session: .init(userID: pair.alice.id, activeCoupleID: pair.couple),
            reason: .manualRefresh, pendingOperationStore: store
        )
    }

    func enqueue(createdAt: Date) async throws -> SyncClientOperation {
        keys.install(pair.session(for: pair.alice))
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1, localCreatedAt: createdAt)
        try await store.enqueue(.init(
            ownerUserID: pair.alice.id, operation: operation, operationKind: operationKind,
            idempotencyScope: "memory/edit", requestData: Data(#"{"title":"Old edit"}"#.utf8), coupleID: pair.couple
        ))
        return operation
    }

    func interrupt(
        createdAt: Date = Date.now.addingTimeInterval(-30 * 86_400)
    ) async throws -> PendingSyncOperationSnapshot {
        let operation = try await enqueue(createdAt: createdAt)
        try await store.markSending(clientOperationID: operation.id, at: createdAt)
        try await store.resetInFlight(ownerUserID: pair.alice.id)
        return try #require(try await stored().first)
    }

    func stored() async throws -> [PendingSyncOperationSnapshot] {
        try #require(try await store.operationsForMediaRetention(ownerUserID: pair.alice.id, kind: operationKind))
    }

    func drain(_ lookup: @escaping OperationReceiptLookup) -> PendingSyncOperationDrainStream {
        .init(handlers: [self], access: access, receiptLookup: lookup)
    }

    func resolve(_ lookup: @escaping OperationReceiptLookup) async throws {
        let queued = try await interrupt()
        try await store.markSending(clientOperationID: queued.operation.id, at: .now)
        try await PaeoniaEncryption.$pendingIdentity.withValue(keys.requireOnlineIdentity()) {
            _ = try await sendRecoveringRotation(queued, context: context, access: access, lookup: lookup)
        }
    }

    func send(
        _: PendingSyncOperationSnapshot, context _: SyncContext
    ) throws -> PendingSyncOperationSendResult {
        Issue.record("An uncertain edit was sent a second time")
        return .succeeded
    }
}
