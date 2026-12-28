import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// The server's receipts last 30 days, so the phone can't ask about an older try, and it stops most writes
/// then. A new memory and an added photo go on, because the server takes each ID only once.
@MainActor
struct MemoryAfterLongLapseTests {
    private let phone: RefusalPhone
    private let keys = EncryptionAccessState.HistoryAccess(archive: UUID(), revision: UUID())
    private static let noAccess = PaeoniaConvexError.server(
        code: "42501", message: "active entitled couple access is required"
    )
    private static let tooManyRequests = PaeoniaConvexError.server(
        code: "53300", message: "too many requests: mediaUpload"
    )

    init() async throws {
        phone = try await RefusalPhone()
        try await phone.open(keys)
    }

    /// One run of the queue that gets nothing through. The server checks the subscription before it takes a
    /// photo, so not even that goes up.
    private func tryInVain(_ error: any Error = noAccess) async throws {
        await phone.uploads.refuse(error)
        await phone.server.refuse(error)
        try await phone.drain()
        await phone.uploads.refuse(nil)
        await phone.server.refuse(nil)
    }

    /// The subscription ends, and comes back when everything on the phone is 40 days old.
    private func lapse() async throws {
        try await phone.lapse()
        try phone.changeQueue { write in
            // The app notes the couple when it queues a write, from keys that this phone doesn't have.
            if PendingSyncScope(stored: write.idempotencyScope).coupleID == nil {
                write.idempotencyScope = PendingSyncScope(name: write.idempotencyScope, coupleID: phone.couple).stored
            }
            write.localCreatedAt = write.localCreatedAt.addingTimeInterval(-40 * 86_400)
        }
        await phone.server.forgetReceipts()
        await phone.uploads.forgetReceipts()
    }

    /// The person opens the app, and it sends what waits. A new launch knows only what is on disk.
    private func launch() async throws {
        MemoryRecordCache.shared.invalidate(container: phone.container, ownerUserID: phone.owner)
        PendingSyncOperationCache.shared.invalidate(container: phone.container, ownerUserID: phone.owner)
        try await phone.open(keys)
        try await phone.drain(.manualRefresh) { _, _, _ in throw ContentProtectionError.expired }
    }

    /// The person deletes a stopped change of this kind under "Unconfirmed changes" in the encryption settings.
    private func takeOutOfQueue(_ kind: SyncPendingOperationKind) throws {
        let context = ModelContext(phone.container)
        for write in try context.fetch(FetchDescriptor<LocalPendingSyncOperation>()) where write.operationKind == kind {
            context.delete(write)
        }
        try context.save()
    }

    enum FirstTry: CaseIterable {
        case refusedAsTheSubscriptionEnded, withoutInternet, appQuitMeanwhile, stopped
    }

    private func leave(after firstTry: FirstTry) throws {
        try phone.changeQueue { write in
            if firstTry == .appQuitMeanwhile { write.status = .sending }
            if firstTry == .stopped { write.status = .unconfirmed }
        }
    }

    @Test(arguments: FirstTry.allCases)
    func aMemoryThatWasTriedIsSentAfterALongLapse(firstTry: FirstTry) async throws {
        let memoryID = try await phone.saveMemory(photos: 1)
        #expect(await phone.edit(memoryID, title: "Loch", date: "2026-06-30"))
        let before = try #require(phone.model.record(for: memoryID))
        try await tryInVain(firstTry == .withoutInternet ? URLError(.notConnectedToInternet) : Self.noAccess)

        try await lapse()
        try leave(after: firstTry)
        await phone.model.load()
        #expect(phone.model.record(for: memoryID) == before)
        for _ in 0 ..< 2 { try await launch() }

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == before.snapshot.visibleMemoryMediaIDs)
        #expect(await phone.server.updates.last?.title == "Loch")
        #expect(try await phone.isIdle())
    }

    enum Failure: CaseIterable {
        case noInternet, tooManyRequests
    }

    /// An earlier build emptied the memory. The update fills it again, and then the first try fails.
    @Test(arguments: Failure.allCases)
    func aRefilledMemoryGetsMoreThanOneTry(failure: Failure) async throws {
        let memoryID = try await phone.saveMemory(photos: 1)
        try await lapse()
        try await phone.emptyMemories()

        await phone.uploads.refuse(failure == .noInternet ? URLError(.notConnectedToInternet) : Self.tooManyRequests)
        for _ in 0 ..< 3 { try await launch() }
        #expect(await phone.server.memories.isEmpty)
        await phone.uploads.refuse(nil)
        try await launch()

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs.count == 1)
        #expect(try await phone.isIdle())
    }

    /// The server took the first try, and the phone never heard. With a photo, the server knows the upload,
    /// and without one it knows the memory.
    @Test(arguments: [0, 1])
    func aMemoryThatArrivedIsNotMadeTwice(photos: Int) async throws {
        let memoryID = try await phone.saveMemory(photos: photos)
        await phone.server.loseNextAnswer()
        try await phone.drain()
        let arrived = try #require(await phone.server.memories[memoryID])

        try await lapse()
        for _ in 0 ..< 3 { try await launch() }

        #expect(await phone.server.memories == [memoryID: arrived])
        #expect(await phone.server.everShown.count == photos)
        let kept = try await phone.records.load(ownerUserID: phone.owner, includeHidden: true)
        #expect(kept.map(\.snapshot.memoryID) == [memoryID])
        #expect(phone.model.record(for: memoryID)?.snapshot.title == "Lake")
    }

    enum Removal: CaseIterable {
        case afterARefusedTry, afterATryThatArrived
        /// Earlier builds left the photo in the write, and only the queued removal to say it.
        case onAnEarlierBuild
    }

    @Test(arguments: Removal.allCases, [true, false])
    func aRemovedPhotoStaysOut(removal: Removal, isEmptied: Bool) async throws {
        let memoryID = try await phone.saveMemory(photos: 2)
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        let create = try #require(try await phone.queued(.createMemory).first)
        if removal == .afterATryThatArrived {
            await phone.server.loseNextAnswer()
            try await phone.drain()
        } else {
            try await tryInVain()
        }
        try await phone.remove(photos[0], from: memoryID)
        if removal == .onAnEarlierBuild {
            try await phone.queue.rewrite([create.operation.id: #require(create.requestData)], discarding: [])
        }
        let tried = await phone.uploads.tried.filter { $0 == photos[0] }.count

        try await lapse()
        if isEmptied { try await phone.emptyMemories() }
        for _ in 0 ..< 3 { try await launch() }

        #expect(await phone.uploads.tried.filter { $0 == photos[0] }.count == tried)
        #expect(await phone.server.everShown.contains(photos[0]) == (removal == .afterATryThatArrived))
        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == [photos[1]])
        #expect(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs == [photos[1]])
    }

    /// The person deleted the memory while it waited, so it must not reach the partner now. That also holds
    /// when they then took the deletion out of the queue.
    @Test(arguments: [true, false])
    func aDeletedMemoryStaysOnThePhone(isDeletionInLine: Bool) async throws {
        let memoryID = try await phone.saveMemory(photos: 1)
        try await tryInVain()
        await phone.model.deleteMemory(try #require(phone.model.record(for: memoryID)))

        try await lapse()
        if !isDeletionInLine { try takeOutOfQueue(.hideMemory) }
        for _ in 0 ..< 3 { try await launch() }

        #expect(await phone.server.memories.isEmpty)
        #expect(phone.model.record(for: memoryID) == nil)
    }

    /// An earlier build left the photo in the memory's write, and the person took its removal out of the queue.
    /// Or they did that with the deletion of their note.
    @Test(arguments: [SyncPendingOperationKind.removeMemoryMedia, .deleteMemoryNote])
    func aMemoryStopsWhenOnlyThePhoneKnowsWhatWasDeleted(deletion: SyncPendingOperationKind) async throws {
        let memoryID = try await phone.saveMemory(photos: 2)
        let photo = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs.first)
        let create = try #require(try await phone.queued(.createMemory).first)
        try await tryInVain()
        if deletion == .removeMemoryMedia {
            try await phone.remove(photo, from: memoryID)
            try await phone.queue.rewrite([create.operation.id: #require(create.requestData)], discarding: [])
        } else {
            _ = try await phone.service.deleteOwnNote(
                ownerUserID: phone.owner, memoryID: memoryID,
                operation: SyncClientOperation(clientID: UUID(), clientSequence: 50)
            )
        }

        try await lapse()
        try takeOutOfQueue(deletion)
        for _ in 0 ..< 3 { try await launch() }
        #expect(await phone.server.memories.isEmpty)
    }

    /// The partner may have changed a shared memory since, and a chat takes the same message twice.
    @Test func otherWritesKeepTheirStop() async throws {
        let shared = try await phone.receiveMemory()
        await phone.model.load()
        #expect(await phone.addPhoto(to: shared))
        #expect(await phone.edit(shared, title: "Mine", date: "2026-06-30"))
        let memoryID = try await phone.saveMemory(photos: 1)
        try await phone.comment(on: memoryID)
        try phone.changeQueue { $0.markSending() }

        try await lapse()
        try await phone.open(keys)

        #expect(try await phone.queued(.createMemory).map(\.attemptCount) == [0])
        #expect(try await phone.queued(.attachMemoryMedia).map(\.attemptCount) == [0])
        #expect(try await phone.queued(.updateMemory).map(\.attemptCount) == [1])
        #expect(try await phone.queued(.createChatThreadWithMessage).map(\.attemptCount) == [1])
    }
}

/// The same for photos that the person adds to a memory the server has.
extension MemoryAfterLongLapseTests {
    private func addTwoPhotos() async throws -> (memoryID: UUID, added: [UUID]) {
        let memoryID = try await phone.saveMemory(photos: 1)
        try await phone.drain()
        let before = try #require(await phone.server.memories[memoryID]?.memoryMediaIDs)
        #expect(await phone.add(phone.twoPhotos(), to: memoryID))
        let all = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        return (memoryID, all.filter { !before.contains($0) })
    }

    @Test(arguments: FirstTry.allCases)
    func anAddedPhotoIsSentAfterALongLapse(firstTry: FirstTry) async throws {
        let (memoryID, added) = try await addTwoPhotos()
        let before = try #require(await phone.server.memories[memoryID]?.memoryMediaIDs)
        try await tryInVain(firstTry == .withoutInternet ? URLError(.notConnectedToInternet) : Self.noAccess)

        try await lapse()
        try leave(after: firstTry)
        for _ in 0 ..< 2 { try await launch() }

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == before + added)
        #expect(await phone.server.attaches.count == 1)
        #expect(try await phone.isIdle())
    }

    @Test func anAddedPhotoThatArrivedIsNotAddedTwice() async throws {
        let (memoryID, added) = try await addTwoPhotos()
        let before = try #require(await phone.server.memories[memoryID]?.memoryMediaIDs)
        await phone.server.loseNextAnswer()
        try await phone.drain()
        let shown = phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs

        try await lapse()
        for _ in 0 ..< 3 { try await launch() }

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == before + added)
        #expect(await phone.server.attaches.count == 1)
        #expect(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs == shown)
    }

    enum AddedRemoval: CaseIterable {
        case afterARefusedTry, afterATryThatArrived, onAnEarlierBuild
        /// The removal was tried too, and stopped.
        case thatStopped
        /// The person then took it out of the queue. An earlier build left the photo in the write.
        case takenOutOfTheQueue
    }

    @Test(arguments: AddedRemoval.allCases)
    func aRemovedAddedPhotoIsNeverSent(removal: AddedRemoval) async throws {
        let (memoryID, added) = try await addTwoPhotos()
        let before = try #require(await phone.server.memories[memoryID]?.memoryMediaIDs)
        let write = try #require(try await phone.queued(.attachMemoryMedia).first)
        if removal == .afterATryThatArrived {
            await phone.server.loseNextAnswer()
            try await phone.drain()
        } else {
            try await tryInVain()
        }
        try await phone.remove(added[0], from: memoryID)
        if removal == .onAnEarlierBuild || removal == .takenOutOfTheQueue {
            try await phone.queue.rewrite([write.operation.id: #require(write.requestData)], discarding: [])
        }
        let tried = await phone.uploads.tried.filter { $0 == added[0] }.count

        try await lapse()
        try phone.changeQueue { if removal == .thatStopped { $0.status = .unconfirmed } }
        if removal == .takenOutOfTheQueue { try takeOutOfQueue(.removeMemoryMedia) }
        for _ in 0 ..< 3 { try await launch() }

        #expect(await phone.uploads.tried.filter { $0 == added[0] }.count == tried)
        #expect(await phone.server.everShown.contains(added[0]) == (removal == .afterATryThatArrived))
        let sent = removal == .takenOutOfTheQueue ? before : before + [added[1]]
        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == sent)
        let shown = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        #expect(added.map(shown.contains) == [false, true])
    }

    enum Deletion: CaseIterable {
        case byThePerson, byThePersonAndTakenOutOfTheQueue, byThePartner
    }

    @Test(arguments: Deletion.allCases)
    func nothingIsAddedToADeletedMemory(deletion: Deletion) async throws {
        let (memoryID, added) = try await addTwoPhotos()
        try await tryInVain()
        let tried = await phone.uploads.tries
        if deletion == .byThePartner {
            await phone.server.partnerDeletes(memoryID)
        } else {
            await phone.model.deleteMemory(try #require(phone.model.record(for: memoryID)))
        }

        try await lapse()
        if deletion == .byThePersonAndTakenOutOfTheQueue { try takeOutOfQueue(.hideMemory) }
        for _ in 0 ..< 3 { try await launch() }

        #expect(await phone.server.attaches.isEmpty)
        #expect(await phone.server.everShown.isDisjoint(with: added))
        #expect(phone.model.record(for: memoryID) == nil)
        // The phone can't know of the partner's deletion before the server refuses the photos.
        if deletion == .byThePartner {
            #expect(try await phone.isIdle())
        } else {
            #expect(await phone.uploads.tries == tried)
        }
    }
}
