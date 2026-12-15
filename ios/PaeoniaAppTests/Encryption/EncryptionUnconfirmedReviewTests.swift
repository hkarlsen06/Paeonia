import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct EncryptionUnconfirmedReviewTests {
    @Test func offlineRemovalLeavesOtherAccountsAndOrdinaryDraftsIntact() async throws {
        let pair = EncryptionFixture.Pair()
        let alice = pair.session(for: pair.alice)
        let bob = pair.session(for: pair.bob)
        let keys = PaeoniaEncryption.inMemory()
        keys.installOffline(alice)
        let local = try PaeoniaLocalStore(inMemory: true)
        let context = ModelContext(local.container)
        let stopped = seed(pair.alice.id, status: .unconfirmed, in: context)
        let queued = seed(pair.alice.id, status: .queued, in: context)
        let other = seed(pair.bob.id, status: .unconfirmed, in: context)
        try context.save()
        let store = UnconfirmedDeliveryStore(local: { local }, encryption: keys)
        let review = EncryptionUnconfirmedReview(service: UnconfirmedDeliveries(
            list: { try await store.list($0) },
            remove: { try await store.remove($1, for: $0) }
        )) { try? keys.requireIdentity() }

        await refresh(review)
        let selected = try #require(review.snapshot?.items.first)
        #expect(review.snapshot?.items.map(\.id) == [stopped])
        keys.lock()
        #expect(review.snapshot == nil)
        await refresh(review)
        keys.install(bob)
        await refresh(review)
        await review.remove(selected, for: alice.identity)
        #expect(review.snapshot?.items.map(\.id) == [other])
        keys.installOffline(alice)
        #expect(review.snapshot == nil)
        await refresh(review)
        #expect(review.snapshot?.items == [selected])
        await review.remove(selected, for: alice.identity)
        #expect(review.snapshot == nil)

        let remaining = try ModelContext(local.container).fetch(FetchDescriptor<LocalPendingSyncOperation>())
        #expect(Set(remaining.map(\.clientOperationID)) == [queued, other])
        #expect(remaining.allSatisfy { $0.requestData == Data([0x01]) })
    }

    @Test func lateReadNeverReplacesAnotherOwnersReview() async {
        let pair = EncryptionFixture.Pair()
        let keys = PaeoniaEncryption.inMemory()
        keys.install(pair.session(for: pair.alice))
        let old = UnconfirmedDelivery(id: UUID(), kind: .postStory, createdAt: .now)
        let new = UnconfirmedDelivery(id: UUID(), kind: .sendThreadMessage, createdAt: .now)
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let review = EncryptionUnconfirmedReview(service: UnconfirmedDeliveries(
            list: { identity in
                guard identity.userID == pair.alice.id else { return [new] }
                started.continuation.finish()
                for await _ in resume.stream {}
                return [old]
            },
            remove: { _, _ in Issue.record("Reading pending work cannot remove it.") }
        )) { try? keys.requireIdentity() }
        let earlier = Task { await refresh(review) }
        for await _ in started.stream {}
        keys.install(pair.session(for: pair.bob))
        await refresh(review)
        resume.continuation.finish()
        await earlier.value
        #expect(review.snapshot?.items == [new])
    }

    @Test func aPendingReviewReadCannotRestoreTheRemovedCopyOrHideAnotherChange() async {
        let pair = EncryptionFixture.Pair()
        let owner = pair.session(for: pair.alice).identity
        let earlier = UnconfirmedDelivery(id: UUID(), kind: .postStory, createdAt: .now)
        let later = UnconfirmedDelivery(id: UUID(), kind: .submitDailyAnswer, createdAt: .now)
        let reads = AsyncStream<[UnconfirmedDelivery]>.makeStream()
        reads.continuation.yield([earlier])
        reads.continuation.yield([earlier, later])
        let started = AsyncStream<Void>.makeStream()
        let resume = AsyncStream<Void>.makeStream()
        let review = EncryptionUnconfirmedReview(service: UnconfirmedDeliveries(
            list: { _ in
                for await items in reads.stream {
                    if items.count == 2 {
                        started.continuation.finish()
                        for await _ in resume.stream {}
                    }
                    return items
                }
                return []
            },
            remove: { _, _ in
                reads.continuation.yield([later])
                reads.continuation.finish()
            }
        )) { owner }
        let loading = Task { await refresh(review, changeFrom: owner.userID) }
        for await _ in started.stream {}
        await review.remove(earlier, for: owner)
        resume.continuation.finish()
        await loading.value
        #expect(review.snapshot?.items == [later])
    }

    @Test func refreshedMetadataInvalidatesAnOpenConfirmationAndFailedRemovalKeepsTheCopy() async {
        let pair = EncryptionFixture.Pair()
        let owner = pair.session(for: pair.alice).identity
        let original = UnconfirmedDelivery(id: UUID(), kind: .postStory, createdAt: .now)
        let changed = UnconfirmedDelivery(id: original.id, kind: .sendThreadMessage, createdAt: .now)
        let rows = AsyncStream<[UnconfirmedDelivery]>.makeStream()
        rows.continuation.yield([original])
        rows.continuation.yield([changed])
        rows.continuation.finish()
        let review = EncryptionUnconfirmedReview(service: UnconfirmedDeliveries(
            list: { _ in
                for await values in rows.stream { return values }
                return []
            },
            remove: { _, _ in throw ContentProtectionError.staleRevision }
        )) { owner }
        await refresh(review, changeFrom: pair.bob.id)
        #expect(review.snapshot?.items == [original])
        await refresh(review)
        await review.remove(original, for: owner)
        #expect(review.failures == 0)
        #expect(review.snapshot?.items == [changed])
        await review.remove(changed, for: owner)
        #expect(review.failures == 1)
        #expect(review.removing == nil)
        #expect(review.snapshot?.items == [changed])
    }

    private func refresh(_ review: EncryptionUnconfirmedReview, changeFrom userID: UUID? = nil) async {
        await review.observe(changes: AsyncStream { continuation in
            if let userID {
                continuation.yield(.init(domain: .pendingOperations, ownerUserID: userID))
            }
            continuation.finish()
        })
    }

    private func seed(_ owner: UUID, status: SyncPendingOperationStatus, in context: ModelContext) -> UUID {
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        context.insert(LocalPendingSyncOperation(
            ownerUserID: owner, operation: operation, operationKind: .postStory,
            idempotencyScope: "story", requestData: Data([0x01]), status: status
        ))
        return operation.id
    }
}

extension EncryptionUnconfirmedReviewTests {
    @Test func savedMemoryWritingCanBeReadOfflineOnlyInTheOriginalCouple() async throws {
        let pair = EncryptionFixture.Pair()
        let alice = pair.session(for: pair.alice)
        let keys = PaeoniaEncryption.inMemory()
        keys.installOffline(alice)
        let local = try PaeoniaLocalStore(inMemory: true)
        let context = ModelContext(local.container)
        let saved = UnconfirmedDeliveryStore(local: { local }, encryption: keys)
        let memory = UUID()
        let text = "The last ferry sailed on Sunday."
        let data = try JSONEncoder().encode(
            UpsertMemoryNoteOperationPayload(memoryID: memory, expectedRevision: 2, body: text)
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let name = "memory-note:" + memory.encryptionID
        context.insert(LocalPendingSyncOperation(
            ownerUserID: pair.alice.id, operation: operation, operationKind: .upsertMemoryNote,
            idempotencyScope: PendingSyncScope(name: name, coupleID: pair.couple).stored,
            requestData: data, status: .unconfirmed
        ))
        try context.save()
        let copy = try #require(try await saved.list(alice.identity).first)
        #expect(copy.writing == text)
        #expect(copy.id == operation.id)
        let next = EncryptionFixture.Pair().session(for: pair.alice)
        keys.installOffline(next)
        #expect(try await saved.list(next.identity).first?.writing == nil)
        await #expect(throws: ContentProtectionError.revoked) { try await saved.remove(copy, for: alice.identity) }
        keys.installOffline(alice)
        #expect(try await saved.list(alice.identity).first == copy)
        try await saved.remove(copy, for: alice.identity)
        #expect(try await saved.list(alice.identity).isEmpty)
    }
}
