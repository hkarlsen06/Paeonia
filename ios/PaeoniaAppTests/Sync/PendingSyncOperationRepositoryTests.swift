import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

struct PendingSyncOperationRepositoryTests {
    private let owner = UUID()

    @Test func queriesKeepOtherUsersAndFinishedWritesOut() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let queued = try await enqueue(1, in: repository)
        let sending = try await enqueue(2, in: repository)
        let succeeded = try await enqueue(3, in: repository)
        let terminal = try await enqueue(4, in: repository)
        let otherUser = try await enqueue(5, owner: UUID(), in: repository)
        try await repository.markSending(clientOperationID: sending.id, at: Date())
        try await repository.markSending(clientOperationID: succeeded.id, at: Date())
        try await repository.markSucceeded(clientOperationID: succeeded.id, at: Date())
        try await repository.markTerminalFailure(clientOperationID: terminal.id, errorDescription: "no", at: Date())

        let ready = try await repository.readyOperations(ownerUserID: owner, limit: 10, now: Date())
        let inFlight = try await repository.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)

        #expect(ready.map(\.operation.id) == [queued.id])
        #expect(inFlight.map(\.operation.id) == [queued.id, sending.id])
        #expect(!inFlight.contains { $0.operation.id == otherUser.id })
    }

    /// Screens and the drain each have their own repository on one store. A read that started
    /// before a write must not hide that write from the reads after it.
    @Test func aReadThatOverlapsAWriteNeverHidesIt() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let writer = SwiftDataPendingSyncOperationRepository(container: store.container)
        let reader = SwiftDataPendingSyncOperationRepository(container: store.container)
        var hidden = 0
        for sequence in 1...300 {
            // The first write empties the shared cache, so the next read goes to the store.
            _ = try await enqueue(sequence * 2 - 1, in: writer)
            async let overlapping = reader.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
            let written = try await enqueue(sequence * 2, in: writer)
            _ = try await overlapping
            let after = try await reader.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
            if !after.contains(where: { $0.operation.id == written.id }) { hidden += 1 }
        }
        #expect(hidden == 0)
    }

    @Test func nextPendingOperationDateIsTheEarliestRetry() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let early = try await enqueue(1, in: repository)
        let late = try await enqueue(2, in: repository)
        _ = try await enqueue(3, in: repository)
        let now = Date()
        for (operation, delay) in [(early, 60.0), (late, 300.0)] {
            try await repository.markSending(clientOperationID: operation.id, at: now)
            try await repository.markRetryableFailure(
                clientOperationID: operation.id,
                failure: PendingSyncFailure(kind: .offline, description: "offline"),
                nextRetryAt: now.addingTimeInterval(delay),
                at: now
            )
        }

        let next = try await repository.nextPendingOperationDate(ownerUserID: owner, now: now)

        #expect(next == now.addingTimeInterval(60))
    }

    /// "Try again" sends a failed write now. It must not cut short a wait the server asked for, or touch
    /// a write that is on its way.
    @Test func onlyAFailedWriteCanGoBeforeItsDelayEnds() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let now = Date()
        let failures: [PendingSyncFailure] = [
            PendingSyncFailure(PaeoniaConvexError.http(status: 503, body: "")), .retryLater, .tooManyRequests,
            .awaitingAccess(afterSending: false),
        ]
        var writes: [SyncClientOperation] = []
        for (index, failure) in failures.enumerated() {
            let write = try await enqueue(index + 1, in: repository)
            try await repository.markSending(clientOperationID: write.id, at: now)
            try await repository.markRetryableFailure(
                clientOperationID: write.id, failure: failure, nextRetryAt: now.addingTimeInterval(3_600), at: now
            )
            writes.append(write)
        }
        let sending = try await enqueue(9, in: repository)
        try await repository.markSending(clientOperationID: sending.id, at: now)

        for write in writes + [sending] { try await repository.endRetryDelay(clientOperationID: write.id) }

        let ready = try await repository.readyOperations(ownerUserID: owner, limit: 10, now: now)
        #expect(ready.map(\.operation.id) == writes.prefix(2).map(\.id))
        let kept = try await repository.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(kept.last?.status == .sending)
    }

    @Test func deleteCompletedKeepsRecentFailuresAndDropsOldOnes() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let oldFailure = try await enqueue(1, in: repository)
        let recentFailure = try await enqueue(2, in: repository)
        let finished = try await enqueue(3, in: repository)
        let waiting = try await enqueue(4, in: repository)
        let eightDaysAgo = Date().addingTimeInterval(-8 * 24 * 3_600)
        try await repository.markTerminalFailure(
            clientOperationID: oldFailure.id,
            errorDescription: "x",
            at: eightDaysAgo
        )
        try await repository.markTerminalFailure(
            clientOperationID: recentFailure.id,
            errorDescription: "x",
            at: Date()
        )
        try await repository.markSending(clientOperationID: finished.id, at: Date())
        try await repository.markSucceeded(clientOperationID: finished.id, at: Date())

        try await repository.deleteCompleted(ownerUserID: owner)

        let remaining = try ModelContext(store.container).fetch(FetchDescriptor<LocalPendingSyncOperation>())
        #expect(Set(remaining.map(\.clientOperationID)) == [recentFailure.id, waiting.id])
    }

    @Test func discardUnsentRemovesAWaitingWriteAndKeepsOneThatIsSending() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let waiting = try await enqueue(1, in: repository)
        let sending = try await enqueue(2, in: repository)
        try await repository.markSending(clientOperationID: sending.id, at: Date())

        #expect(try await repository.discardUnsent(clientOperationID: waiting.id))
        #expect(try await !repository.discardUnsent(clientOperationID: sending.id))

        let inFlight = try await repository.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.map(\.operation.id) == [sending.id])
        // The drain refuses to start a write that was removed after it read the batch.
        await #expect(throws: PendingSyncOperationClaimError.self) {
            try await repository.markSending(clientOperationID: waiting.id, at: Date())
        }
    }

    @Test func discardUnsentKeepsAWriteThatWasTriedBeforeBecauseTheServerMayHaveIt() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let tried = try await enqueue(1, in: repository)
        try await repository.markSending(clientOperationID: tried.id, at: Date())
        try await repository.markRetryableFailure(
            clientOperationID: tried.id,
            failure: PendingSyncFailure(kind: .offline, description: "The connection was lost"),
            nextRetryAt: nil,
            at: Date()
        )

        #expect(try await !repository.discardUnsent(clientOperationID: tried.id))

        let inFlight = try await repository.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.map(\.operation.id) == [tried.id])
    }

    @Test func aSendCompletedBetweenLookupAndCancellationWasNotCancelled() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let send = try await enqueue(1, in: repository)
        try await repository.markSending(clientOperationID: send.id, at: Date())
        try await repository.markSucceeded(clientOperationID: send.id, at: Date())
        try await repository.deleteCompleted(ownerUserID: owner)

        #expect(try await !repository.discardUnsent(clientOperationID: send.id))
    }

    @Test func resetInFlightPutsInterruptedWritesBackInTheQueue() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let interrupted = try await enqueue(1, in: repository)
        try await repository.markSending(clientOperationID: interrupted.id, at: Date())

        try await repository.resetInFlight(ownerUserID: owner)

        let ready = try await repository.readyOperations(ownerUserID: owner, limit: 10, now: Date())
        #expect(ready.map(\.operation.id) == [interrupted.id])
        #expect(ready.first?.status == .retrying)
    }

    @Test func onlyChangesAScreenCanSeePostToTheStore() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataPendingSyncOperationRepository(container: store.container)
        let operation = try await enqueue(1, in: repository)
        let marker = UUID()
        let stream = LocalStoreChanges.changes(in: .pendingOperations)
            .filter { $0.ownerUserID == owner || $0.ownerUserID == marker }

        // Starting to send, cleanup and a restart reset change nothing on screen.
        try await repository.markSending(clientOperationID: operation.id, at: Date())
        try await repository.resetInFlight(ownerUserID: owner)
        try await repository.deleteCompleted(ownerUserID: owner)
        LocalStoreChanges.post(.pendingOperations, ownerUserID: marker)
        try await repository.markSending(clientOperationID: operation.id, at: Date())
        try await repository.markSucceeded(clientOperationID: operation.id, at: Date())

        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next()?.ownerUserID == marker)
        #expect(await iterator.next()?.ownerUserID == owner)
    }

    @discardableResult
    private func enqueue(
        _ sequence: Int,
        owner: UUID? = nil,
        in repository: any PendingSyncOperationPersisting
    ) async throws -> SyncClientOperation {
        let operation = SyncClientOperation(
            clientID: UUID(),
            clientSequence: Int64(sequence),
            localCreatedAt: Date(timeIntervalSince1970: TimeInterval(1_000 + sequence))
        )
        try await repository.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: owner ?? self.owner,
                operation: operation,
                operationKind: .submitDailyAnswer,
                idempotencyScope: "test:\(operation.id)"
            )
        )
        return operation
    }
}
