import Foundation
import Testing
@testable import PaeoniaApp

struct LocalStoreChangesTests {
    /// Waits for the next change that belongs to `owner`. Other tests post to
    /// the same center, so every assertion filters on a unique owner.
    private func next(
        _ stream: AsyncStream<LocalStoreChange>,
        owner: UUID
    ) async -> LocalStoreChange? {
        for await change in stream where change.ownerUserID == owner {
            return change
        }
        return nil
    }

    @Test func aBurstOfIdenticalWritesReachesASlowConsumerOnce() async {
        let owner = UUID()
        let marker = UUID()
        let stream = LocalStoreChanges.changes(in: .access)

        for _ in 0..<50 {
            LocalStoreChanges.post(.access, ownerUserID: owner)
        }
        LocalStoreChanges.post(.access, ownerUserID: marker)

        var received: [UUID?] = []
        for await change in stream where change.ownerUserID == owner || change.ownerUserID == marker {
            received.append(change.ownerUserID)
            if change.ownerUserID == marker {
                break
            }
        }
        #expect(received == [owner, marker])
    }

    @Test func mergingNeverHidesAnotherDomain() async {
        let owner = UUID()
        let stream = LocalStoreChanges.changes(in: .dailyChallenge, .pendingOperations)

        LocalStoreChanges.post(.dailyChallenge, ownerUserID: owner)
        for _ in 0..<20 {
            LocalStoreChanges.post(.pendingOperations, ownerUserID: owner)
        }

        var iterator = stream.filter { $0.ownerUserID == owner }.makeAsyncIterator()
        #expect(await iterator.next()?.domain == .dailyChallenge)
        #expect(await iterator.next()?.domain == .pendingOperations)
    }

    @Test func cancellingTheConsumerRemovesTheObserver() async {
        let owner = UUID()
        let received = LockedBox(0)
        let consumer = Task {
            for await change in LocalStoreChanges.changes(in: .access) where change.ownerUserID == owner {
                received.mutate { $0 += 1 }
            }
        }
        try? await Task.sleep(for: .milliseconds(20))
        LocalStoreChanges.post(.access, ownerUserID: owner)
        #expect(await waitUntil { received.value == 1 })

        consumer.cancel()
        await consumer.value
        LocalStoreChanges.post(.access, ownerUserID: owner)
        try? await Task.sleep(for: .milliseconds(30))

        #expect(received.value == 1)
    }

    // MARK: - Repository writes

    @Test func accessSnapshotWritesPostChanges() async throws {
        let owner = UUID()
        let repository = InMemoryAccessSyncSnapshotRepository()
        let stream = LocalStoreChanges.changes(in: .access)

        var iterator = stream.filter { $0.ownerUserID == owner }.makeAsyncIterator()
        try await repository.save(
            AccessSyncSnapshot(ownerUserID: owner, userEntitlement: nil, coupleEntitlement: nil, relationshipState: nil)
        )
        #expect(await iterator.next()?.domain == .access)
    }

    @Test func swiftDataSnapshotWriteWaitsForTheSaveThenPosts() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataAccessSyncSnapshotRepository(container: store.container)
        let owner = UUID()
        let stream = LocalStoreChanges.changes(in: .access)

        try await repository.save(
            AccessSyncSnapshot(ownerUserID: owner, userEntitlement: nil, coupleEntitlement: nil, relationshipState: nil)
        )

        #expect(await next(stream, owner: owner)?.domain == .access)
        // A view model that re-reads on the change sees the committed row.
        #expect(try await repository.load(ownerUserID: owner)?.ownerUserID == owner)
    }

    @Test func memoryWritesPostChanges() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let repository = SwiftDataMemoryRecordRepository(container: store.container)
        let owner = UUID()
        let stream = LocalStoreChanges.changes(in: .memories, .access)
        let row = MemoryRemoteRow.fixture(
            ownerUserID: owner, memoryID: UUID(), coupleID: UUID(), title: "Bergen", syncUpdatedAt: Date()
        )
        try await repository.saveRemote([row], ownerUserID: owner, mergePolicy: .preserveLocalChanges)

        // A missed write reaches this marker and fails immediately instead of waiting forever.
        LocalStoreChanges.post(.access, ownerUserID: owner)
        #expect(await next(stream, owner: owner)?.domain == .memories)
        #expect(try await repository.load(ownerUserID: owner, memoryID: row.memoryID)?.snapshot.title == row.title)
    }

    /// A read that started before a write must not hide that write from the reads after it.
    @Test func aMemoryReadThatOverlapsAWriteNeverHidesIt() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let writer = SwiftDataMemoryRecordRepository(container: store.container, mediaCache: nil)
        let reader = SwiftDataMemoryRecordRepository(container: store.container, mediaCache: nil)
        let owner = UUID()
        let couple = UUID()
        var hidden = 0
        for index in 1...300 {
            let row = MemoryRemoteRow.fixture(
                ownerUserID: owner, memoryID: UUID(), coupleID: couple, title: "Bergen \(index)",
                syncUpdatedAt: Date()
            )
            async let overlapping = reader.load(ownerUserID: owner)
            try await writer.saveRemote([row], ownerUserID: owner, mergePolicy: .preserveLocalChanges)
            _ = try await overlapping
            let after = try await reader.load(ownerUserID: owner, memoryID: row.memoryID)
            if after == nil { hidden += 1 }
        }
        #expect(hidden == 0)
    }

    /// Leaving the relationship must not leave its memories in the shared cache.
    @Test func aMemoryReadThatOverlapsAPurgeNeverBringsThemBack() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let memories = SwiftDataMemoryRecordRepository(container: store.container, mediaCache: nil)
        let reader = SwiftDataMemoryRecordRepository(container: store.container, mediaCache: nil)
        let privacy = SwiftDataLocalPrivacyRecordStore(container: store.container)
        let owner = UUID()
        let couple = UUID()
        var returned = 0
        for _ in 1...40 {
            let rows = (1...20).map { index in
                MemoryRemoteRow.fixture(
                    ownerUserID: owner, memoryID: UUID(), coupleID: couple, title: "Bergen \(index)",
                    syncUpdatedAt: Date()
                )
            }
            try await memories.saveRemote(rows, ownerUserID: owner, mergePolicy: .preserveLocalChanges)
            let reading = Task { while !Task.isCancelled { _ = try await reader.load(ownerUserID: owner) } }
            try await privacy.purgeRelationshipContent(ownerUserID: owner, clearAccessSnapshot: false)
            reading.cancel()
            try await reading.value
            if try await !reader.load(ownerUserID: owner).isEmpty { returned += 1 }
        }
        #expect(returned == 0)
    }

    @Test func locationWritesPostTheirOwnDomains() async throws {
        let store = try PaeoniaLocalStore(inMemory: true)
        let visibility = SwiftDataLocationVisibilityRepository(container: store.container)
        let owner = UUID()
        let couple = UUID()
        let stream = LocalStoreChanges.changes(in: .locationVisibility)

        try await visibility.setViewerSharingEnabled(
            ownerUserID: owner,
            coupleID: couple,
            isEnabled: true,
            updatedAt: Date()
        )

        #expect(await next(stream, owner: owner)?.domain == .locationVisibility)
    }

    @Test func pendingOperationEnqueuePostsChanges() async throws {
        let repository = InMemoryPendingSyncOperationRepository()
        let owner = UUID()
        let stream = LocalStoreChanges.changes(in: .pendingOperations)
        let operation = SyncClientOperation(
            id: UUID(),
            clientID: UUID(),
            clientSequence: 1,
            localCreatedAt: Date()
        )

        try await repository.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: owner,
                operation: operation,
                operationKind: .submitDailyAnswer,
                idempotencyScope: "daily:test"
            )
        )

        #expect(await next(stream, owner: owner)?.domain == .pendingOperations)
    }
}
