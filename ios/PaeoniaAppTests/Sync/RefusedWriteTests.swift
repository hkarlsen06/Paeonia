import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

/// A write the server refuses for good leaves the send queue and stays on the phone until the person
/// sends it again or deletes what it belongs to.
struct RefusedWriteTests {
    private let owner = UUID()

    @Test(arguments: [false, true])
    func aRefusedWriteIsNeverSentByItselfAndNeverTooOldToKeep(swiftData: Bool) async throws {
        let store = try makeStore(swiftData: swiftData)
        let write = try await enqueue(in: store)
        try await refuse(write, at: Date(timeIntervalSinceNow: -60 * 24 * 3_600), in: store)

        try await store.deleteCompleted(ownerUserID: owner)

        #expect(try await store.readyOperations(ownerUserID: owner, limit: 10, now: .distantFuture).isEmpty)
        #expect(try await store.nextPendingOperationDate(ownerUserID: owner, now: Date()) == nil)
        #expect(try await store.inFlightOperations(ownerUserID: owner, kind: .attachMemoryMedia).isEmpty)
        let kept = try await store.refusedOperations(ownerUserID: owner, kind: .attachMemoryMedia)
        #expect(kept.map(\.requestData) == [Data("photos".utf8)])
        // The launch cleanup reads this before it deletes a photo or a video.
        let files = try #require(try await store.operationsForMediaRetention(
            ownerUserID: owner, kind: .attachMemoryMedia
        ))
        #expect(files.map(\.operation.id) == [write.id])
    }

    /// After a month the drain first asks the server whether a tried write got through
    /// (`mustConfirmDelivery`). It did not, or the server would have repeated its answer.
    @Test(arguments: [false, true])
    func sendingItAgainIsAFirstTryOfTheSameWrite(swiftData: Bool) async throws {
        let store = try makeStore(swiftData: swiftData)
        let write = try await enqueue(at: Date(timeIntervalSinceNow: -60 * 24 * 3_600), in: store)
        try await refuse(write, in: store)

        try await store.requeue([write.id])

        let ready = try #require(try await store.readyOperations(ownerUserID: owner, limit: 10, now: Date()).first)
        #expect(ready.operation == write)
        #expect(ready.requestData == Data("photos".utf8))
        #expect(!ready.mustConfirmDelivery(in: SyncSession(userID: owner)))
        #expect(try await store.refusedOperations(ownerUserID: owner, kind: .attachMemoryMedia).isEmpty)
    }

    /// The server may have a write whose answer got lost, so putting it back in line keeps its tries.
    @Test(arguments: [false, true])
    func onlyARefusedWriteForgetsItsTries(swiftData: Bool) async throws {
        let store = try makeStore(swiftData: swiftData)
        let failed = try await enqueue(in: store)
        let sending = try await enqueue(in: store)
        for write in [failed, sending] { try await store.markSending(clientOperationID: write.id, at: Date()) }
        try await store.markRetryableFailure(
            clientOperationID: failed.id, failure: .retryLater, nextRetryAt: .distantFuture, at: Date()
        )

        try await store.requeue([failed.id, sending.id])
        try await store.discard([sending.id])

        let waiting = try await store.inFlightOperations(ownerUserID: owner, kind: .attachMemoryMedia)
        let states = Dictionary(uniqueKeysWithValues: waiting.map { ($0.operation.id, $0) })
        #expect(states[failed.id]?.status == .queued)
        #expect(states[failed.id]?.nextRetryAt == nil)
        #expect(states[failed.id]?.attemptCount == 1)
        #expect(states[sending.id]?.status == .sending)
    }

    @Test(arguments: [false, true])
    func aWriteTakesThePlaceOfTheOnesItReplaces(swiftData: Bool) async throws {
        let store = try makeStore(swiftData: swiftData)
        let refused = try await enqueue(in: store)
        let other = try await enqueue(in: store)
        try await refuse(refused, in: store)

        let edited = try await enqueue(replacing: [refused.id], in: store)

        let waiting = try await store.inFlightOperations(ownerUserID: owner, kind: .attachMemoryMedia)
        #expect(Set(waiting.map(\.operation.id)) == [other.id, edited.id])
        #expect(try await store.refusedOperations(ownerUserID: owner, kind: .attachMemoryMedia).isEmpty)
    }

    private func makeStore(swiftData: Bool) throws -> any PendingSyncOperationPersisting {
        if !swiftData { return InMemoryPendingSyncOperationRepository() }
        return SwiftDataPendingSyncOperationRepository(container: try PaeoniaLocalStore(inMemory: true).container)
    }

    private func enqueue(
        at date: Date = Date(), replacing: Set<UUID> = [], in store: any PendingSyncOperationPersisting
    ) async throws -> SyncClientOperation {
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1, localCreatedAt: date)
        var request = PendingSyncOperationRequest(
            ownerUserID: owner, operation: operation, operationKind: .attachMemoryMedia,
            idempotencyScope: "test:\(operation.id)", requestData: Data("photos".utf8)
        )
        request.replacing = replacing
        try await store.enqueue(request)
        return operation
    }

    private func refuse(
        _ write: SyncClientOperation, at date: Date = Date(), in store: any PendingSyncOperationPersisting
    ) async throws {
        try await store.markSending(clientOperationID: write.id, at: date)
        try await store.markRefused(clientOperationID: write.id, errorDescription: "no", at: date)
    }
}
