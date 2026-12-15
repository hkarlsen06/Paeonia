import Foundation
import SwiftData
import Synchronization
import Testing
@testable import PaeoniaApp

/// The server keeps operation receipts for 30 days. A lost reply can
/// outlive that window without a key change or a new installation.
struct UnconfirmedDeliveryTests {
    @Test(arguments: [false, true])
    func anOldInterruptedEditCannotBeSentAgainAfterItsReceiptExpires(swiftData: Bool) async throws {
        let env = try Environment(swiftData: swiftData)
        let edit = try await env.enqueue()
        try await env.interrupted(edit)
        let handler = Handler()
        let lookups = Mutex(0)
        let drain = env.drain(handler) { operation, kind, epoch in
            #expect(kind == "update_memory")
            #expect(operation == edit.operation)
            #expect(epoch == env.pair.epoch)
            lookups.withLock { $0 += 1 }
            return .init(committed: false)
        }
        try await drain.push(context: env.context())
        try await env.store.resetInFlight(ownerUserID: env.owner)
        try await env.store.deleteCompleted(ownerUserID: env.owner)
        for reason in [SyncRequestReason.startup, .manualRefresh, .foreground, .localChange, .manualRefresh] {
            try await drain.push(context: env.context(reason))
        }
        #expect(lookups.withLock { $0 } == 1)
        #expect(await handler.sent.isEmpty)
        #expect(await handler.confirmed.isEmpty)
        let preserved = try #require(try await env.store.operationsForMediaRetention(
            ownerUserID: env.owner, kind: .updateMemory
        ))
        #expect(preserved.map(\.requestData) == [edit.requestData])
        #expect(try await env.store.nextPendingOperationDate(ownerUserID: env.owner, now: .now) == nil)
        await #expect(throws: PendingSyncOperationClaimError.notPending) {
            try await env.store.markSending(clientOperationID: edit.operation.id, at: .now)
        }
        #expect(try await !env.store.discardUnsent(clientOperationID: edit.operation.id))
    }

    @Test(arguments: [false, true])
    func aRecordedReplyCanStillBeReconciledWithoutSendingTheEdit(swiftData: Bool) async throws {
        let env = try Environment(swiftData: swiftData)
        let edit = try await env.enqueue()
        try await env.interrupted(edit, crashed: true)
        let handler = Handler()
        let drain = env.drain(handler) { _, _, _ in .init(committed: true) }
        try await drain.push(context: env.context())
        #expect(await handler.sent.isEmpty)
        #expect(await handler.confirmed == [edit.operation.id])
        #expect(try await env.store.inFlightOperations(ownerUserID: env.owner, kind: .updateMemory).isEmpty)
    }

    @Test(arguments: [false, true])
    func anOldDraftNeverTriedAndARecentRetryBothStillGo(swiftData: Bool) async throws {
        let env = try Environment(swiftData: swiftData)
        let old = try await env.enqueue()
        try await env.store.markRetryableFailure(
            clientOperationID: old.operation.id, failure: .awaitingAccess(afterSending: false),
            nextRetryAt: .distantFuture, at: .now
        )
        let recent = try await env.enqueue(createdAt: .now)
        try await env.interrupted(recent)
        let handler = Handler()
        let drain = env.drain(handler) { _, _, _ in
            Issue.record("No uncertainty beyond the ledger window")
            throw ContentProtectionError.wrongContext
        }
        try await drain.push(context: env.context())
        #expect(await handler.sent == [old.operation.id, recent.operation.id])
    }

    private nonisolated struct Environment: Sendable {
        let pair = EncryptionFixture.Pair()
        let encryption = PaeoniaEncryption.inMemory()
        let local: PaeoniaLocalStore
        let store: any PendingSyncOperationPersisting
        var owner: UUID { pair.alice.id }

        init(swiftData: Bool) throws {
            local = try PaeoniaLocalStore(inMemory: true)
            if swiftData {
                store = SwiftDataPendingSyncOperationRepository(container: local.container)
            } else {
                store = InMemoryPendingSyncOperationRepository()
            }
            encryption.install(pair.session(for: pair.alice))
        }

        func enqueue(
            createdAt: Date = Date().addingTimeInterval(-31 * 86_400)
        ) async throws -> PendingSyncOperationRequest {
            let request = PendingSyncOperationRequest(
                ownerUserID: owner,
                operation: .init(clientID: UUID(), clientSequence: 42, localCreatedAt: createdAt),
                operationKind: .updateMemory, idempotencyScope: "memory/edit",
                requestData: Data(#"{"title":"An earlier edit"}"#.utf8), coupleID: pair.couple
            )
            try await store.enqueue(request)
            return request
        }

        func interrupted(_ request: PendingSyncOperationRequest, crashed: Bool = false) async throws {
            let id = request.operation.id
            try await store.markSending(clientOperationID: id, at: request.operation.localCreatedAt)
            if crashed {
                try await store.resetInFlight(ownerUserID: owner)
            } else {
                try await store.markRetryableFailure(
                    clientOperationID: id, failure: .awaitingAccess(afterSending: true),
                    nextRetryAt: .distantPast, at: request.operation.localCreatedAt
                )
            }
        }

        func drain(_ handler: Handler, lookup: @escaping OperationReceiptLookup) -> PendingSyncOperationDrainStream {
            PendingSyncOperationDrainStream(
                handlers: [handler], access: .init { try encryption.requireIdentity() }, receiptLookup: lookup
            )
        }

        func context(_ reason: SyncRequestReason = .manualRefresh) -> SyncContext {
            SyncContext(
                session: .init(userID: owner, activeCoupleID: pair.couple),
                reason: reason, pendingOperationStore: store
            )
        }
    }

    private actor Handler: PendingSyncOperationHandling {
        nonisolated let operationKind = SyncPendingOperationKind.updateMemory
        private(set) var sent: [UUID] = []
        private(set) var confirmed: [UUID] = []

        func send(
            _ operation: PendingSyncOperationSnapshot, context: SyncContext
        ) async throws -> PendingSyncOperationSendResult {
            #expect(try await context.pendingOperationStore.isSending(operation))
            sent.append(operation.operation.id)
            return .succeeded
        }

        func reconcile(
            _ receipt: OperationAcknowledgment, for operation: PendingSyncOperationSnapshot, context: SyncContext
        ) async throws -> PendingSyncOperationSendResult {
            #expect(try await context.pendingOperationStore.isSending(operation))
            #expect(receipt.committed)
            confirmed.append(operation.operation.id)
            return .succeeded
        }
    }
}
