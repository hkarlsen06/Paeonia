import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// A photo the person removed is never sent, and one the server already took comes off again. The write
/// that names the photo remembers it, because the memory on the phone can forget, such as after a new key.
@MainActor
struct MemoryRemovedPhotoTests {
    /// How far the write that names the photo has come when the person removes it.
    enum Moment: CaseIterable {
        case waiting, failed, beingSent, takenWithoutAnAnswer, refused, beingRefused
    }

    enum Memory: CaseIterable {
        case new, shared, sharedAndTheKeyIsNewAtOnce
    }

    private static let internalError = PaeoniaConvexError.server(code: "XX000", message: "internal error")

    /// One of two photos. The app quits right after the removal, before the edit is sent again.
    @Test(arguments: Moment.allCases, Memory.allCases)
    func aRemovedPhotoStaysRemoved(moment: Moment, memory: Memory) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory(photos: memory == .new ? 2 : 0)
        if memory != .new {
            try await phone.drain()
            #expect(await phone.add(phone.twoPhotos(), to: memoryID))
        }
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        let (removed, kept) = (photos[0], photos[1])
        try await reach(moment, memory, removing: removed, from: memoryID, on: phone)
        let tries = await phone.uploads.tried.count { $0 == removed }

        if memory == .sharedAndTheKeyIsNewAtOnce { try await phone.loseHistory(of: memoryID) }
        try await phone.drain()
        if memory != .new { try await phone.loseHistory(of: memoryID) }
        await phone.uploads.refuse(nil)
        await phone.server.refuse(nil)
        await phone.model.sendAgain(memoryID)
        try await phone.drain(.manualRefresh)
        try await phone.drain(.manualRefresh)

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == [kept])
        #expect(await phone.server.everShown.contains(removed) == (moment == .takenWithoutAnAnswer))
        #expect(await phone.uploads.tried.count { $0 == removed } == tries)
        #expect(phone.model.record(for: memoryID)?.snapshot.media.contains { $0.memoryMediaID == removed } != true)
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(try await phone.isIdle())
        #expect(phone.sealedCopies.isEmpty)
    }

    private func reach(
        _ moment: Moment, _ memory: Memory, removing photo: UUID, from memoryID: UUID, on phone: RefusalPhone
    ) async throws {
        let remove: @Sendable () async -> Void = { [phone] in try? await phone.remove(photo, from: memoryID) }
        switch moment {
        case .waiting:
            break
        case .failed:
            await phone.server.refuse(Self.internalError)
            try await phone.drain()
        case .beingSent:
            let write = try #require(try await phone.queue.inFlightOperations(
                ownerUserID: phone.owner, kind: memory == .new ? .createMemory : .attachMemoryMedia
            ).first)
            try await phone.queue.markSending(clientOperationID: write.operation.id, at: Date())
        case .takenWithoutAnAnswer:
            await phone.server.loseNextAnswer()
            try await phone.drain()
        case .refused:
            await phone.server.refuse(MemoryRefusalTests.tooMany)
            try await phone.drain()
        case .beingRefused:
            await phone.uploads.refuse(MemoryRefusalTests.tooMany, meanwhile: remove)
            return try await phone.drain()
        }
        await remove()
        try await phone.queue.resetInFlight(ownerUserID: phone.owner)
    }

    /// The second photo is removed while the first one goes up, so it never leaves the phone.
    @Test(arguments: [false, true])
    func aPhotoRemovedWhileAnotherGoesUpIsNotUploaded(isNew: Bool) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory(photos: isNew ? 2 : 0)
        if !isNew {
            try await phone.drain()
            #expect(await phone.add(phone.twoPhotos(), to: memoryID))
        }
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        await phone.uploads.refuse(nil) { [phone] in try? await phone.remove(photos[1], from: memoryID) }

        try await phone.drain()
        try await phone.drain(.manualRefresh)

        #expect(await phone.uploads.tried == [photos[0]])
        #expect(await phone.server.everShown == [photos[0]])
        #expect(try await phone.isIdle())
    }

    /// A video and a Live Photo went up, and then the server refused to add them.
    @Test(arguments: [1, 2])
    func whatBelongsToARemovedPhotoGoesWithIt(count: Int) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        let (video, clip) = (try phone.makeVideo(), try phone.makeVideo())
        let livePhoto = MemoryDraftMedia.Content.livePhoto(makeMemoryTestImageData(color: .systemPink), motion: clip)
        await phone.server.refuseMorePhotos(MemoryRefusalTests.tooMany)
        #expect(await phone.add(
            [MemoryDraftMedia(content: livePhoto, accessibilityText: "Two people"), .init(content: .video(video))],
            to: memoryID
        ))
        try await phone.drain()
        let media = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMedia)
        #expect(media.count == 2)
        #expect(phone.sealedCopies.count == 3)

        for photo in media.prefix(count) { try await phone.remove(photo.memoryMediaID, from: memoryID) }
        await phone.model.load()

        #expect(!FileManager.default.fileExists(atPath: clip.fileURL.path))
        #expect(FileManager.default.fileExists(atPath: video.fileURL.path) == (count == 1))
        let gone = media.prefix(count).flatMap { [$0.mediaAssetID, $0.motionAssetID].compactMap(\.self) }
        #expect(await phone.evictions.assetIDs == Set(gone))
        #expect(phone.sealedCopies.count == (count == 1 ? 1 : 0))
        #expect(phone.model.notSentMemoryIDs == (count == 1 ? [memoryID] : []))
        let refused = try await phone.queue.refusedOperations(ownerUserID: phone.owner, kind: .attachMemoryMedia)
        #expect(refused.count == (count == 1 ? 1 : 0))
        #expect(refused.flatMap(MemoryQueuedUploads.uploads(in:)).allSatisfy { $0.accessibilityText.isEmpty })
        try await phone.drain()
        #expect(try await phone.isIdle() == (count == 2))
    }

    /// The server takes no memory without a photo or a note, so this one waits for more on the phone, with
    /// the title the person gave it.
    @Test func aNewMemoryThatLosesItsOnlyPhotoKeepsItsWords() async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory(photos: 1, note: "")
        await phone.removePhotos(from: memoryID, count: 1)
        try await phone.drain()

        #expect(await phone.uploads.tried.isEmpty)
        #expect(await phone.server.everShown.isEmpty)
        #expect(phone.model.record(for: memoryID)?.snapshot.title == "Lake")
        #expect(phone.model.notSentMemoryIDs == [memoryID])

        let base = try #require(phone.model.record(for: memoryID))
        #expect(await phone.model.saveEdits(MemoryEdit(
            base: base, title: "Lake", date: base.snapshot.memoryDate, note: "Cold water", newMedia: [],
            removedMedia: [], place: nil
        )).isSaved)
        try await phone.drain()

        #expect(await phone.server.creates.last?.payload.noteBody == "Cold water")
        #expect(await phone.server.everShown.isEmpty)
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(try await phone.isIdle())
    }

    /// The wrong photo comes off and the right one goes in. The memory goes up with the right one, also when
    /// the phone tried to send it in between.
    @Test(arguments: [false, true])
    func aNewMemoryGoesWithThePhotoThatReplacedItsOnlyOne(triedInBetween: Bool) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory(photos: 1, note: "")
        let wrong = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMedia)
        if triedInBetween {
            await phone.removePhotos(from: memoryID, count: 1)
            try await phone.drain()
        }
        #expect(await phone.add(
            Array(phone.twoPhotos().prefix(1)), to: memoryID, removing: triedInBetween ? [] : wrong
        ))
        try await phone.drain()

        let right = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        #expect(right.count == 1)
        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == right)
        #expect(await phone.server.everShown == Set(right))
        #expect(await phone.uploads.tried == right)
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(try await phone.isIdle())
        #expect(phone.sealedCopies.isEmpty)
    }

    /// The only photo kept from a call is removed before it is sent, and then the person keeps another one.
    @Test func theNextPhotoOfACallGoesAfterTheOnlyOneWasRemoved() async throws {
        let phone = try await RefusalPhone()
        let keep = try #require(phone.model.callPhotoKeeper(callID: UUID()))
        let memoryID = try #require(await keep(makeMemoryTestImageData(color: .systemPink), nil))
        await phone.removePhotos(from: memoryID, count: 1)
        try await phone.drain()
        #expect(phone.model.notSentMemoryIDs == [memoryID])

        #expect(await keep(makeMemoryTestImageData(color: .systemTeal), nil) == memoryID)
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        try await phone.drain()

        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        #expect(photos.count == 1)
        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == photos)
        #expect(await phone.server.everShown == Set(photos))
        #expect(try await phone.isIdle())
    }

    /// The server made the memory with its only photo, and the phone never heard. The photo comes off there.
    @Test func theOnlyPhotoOfAMemoryTheServerAlreadyMadeComesOffThere() async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory(photos: 1, note: "")
        await phone.server.loseNextAnswer()
        try await phone.drain()
        await phone.removePhotos(from: memoryID, count: 1)
        try await phone.drain(.manualRefresh)
        try await phone.drain(.manualRefresh)

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == [])
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(try await phone.isIdle())
    }

    /// The server deleted the uploads, which nothing used for a week, so the phone sends new ones by itself.
    @Test(arguments: [Memory.new, .shared])
    func aRenewalLeavesTheRemovedVideoOut(memory: Memory) async throws {
        let phone = try await RefusalPhone()
        let video = try phone.makeVideo()
        let memoryID = try await phone.saveMemory(photos: memory == .new ? 1 : 0, video: memory == .new ? video : nil)
        if memory != .new {
            try await phone.drain()
            let media = Array(phone.twoPhotos().prefix(1)) + [MemoryDraftMedia(content: .video(video))]
            #expect(await phone.add(media, to: memoryID))
        }
        let media = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        let (kept, removed) = (media[0], media[1])
        await phone.server.refuse(Self.internalError)
        try await phone.drain()
        try await phone.remove(removed, from: memoryID)
        await phone.uploads.deleteUnused()
        await phone.server.refuse(nil)
        if memory != .new { try await phone.loseHistory(of: memoryID) }
        try await phone.drain(.manualRefresh)
        try await phone.drain(.manualRefresh)

        // The kept photo went up, was gone, and went up again.
        #expect(await phone.uploads.tried == [kept, removed, kept, kept])
        #expect(await phone.server.everShown == [kept])
        #expect(!FileManager.default.fileExists(atPath: video.fileURL.path))
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(try await phone.isIdle())
        #expect(phone.sealedCopies.isEmpty)
    }
}

/// What is left when the removal itself is gone, or came from an earlier build.
extension MemoryRemovedPhotoTests {
    /// The queue gave up on the removal, such as after tries that ran out of time. The write remembers alone.
    @Test(arguments: [false, true])
    func aPhotoStaysOutWhenItsRemovalWasGivenUp(isRefused: Bool) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        #expect(await phone.add(phone.twoPhotos(), to: memoryID))
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        await phone.server.refuse(URLError(.timedOut))
        if isRefused {
            await phone.uploads.refuse(MemoryRefusalTests.tooMany) { [phone] in
                try? await phone.remove(photos[0], from: memoryID)
            }
            try await phone.drain()
        } else {
            try await phone.drain()
            try await phone.remove(photos[0], from: memoryID)
        }
        let removal = try #require(try await phone.queue.inFlightOperations(
            ownerUserID: phone.owner, kind: .removeMemoryMedia
        ).first)
        try await phone.queue.markTerminalFailure(
            clientOperationID: removal.operation.id, errorDescription: "Timed out", at: Date()
        )
        await phone.uploads.refuse(nil)
        await phone.server.refuse(nil)
        try await phone.loseHistory(of: memoryID)
        #expect((phone.model.notSentMemoryIDs == [memoryID]) == isRefused)
        await phone.model.sendAgain(memoryID)
        try await phone.drain(.manualRefresh)

        #expect(await phone.server.everShown == [photos[1]])
        #expect(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs == [photos[1]])
        #expect(try await phone.isIdle())
        #expect(phone.sealedCopies.isEmpty)
    }

    /// The build before this one finished the removal and left the photo in the refused write. Only the memory
    /// on the phone still knows.
    @Test func aRemovalThatAnEarlierBuildFinishedStillCounts() async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        #expect(await phone.add(phone.twoPhotos(), to: memoryID))
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        await phone.server.refuseMorePhotos(MemoryRefusalTests.tooMany)
        try await phone.drain()
        let refused = try #require(try await phone.queue.refusedOperations(
            ownerUserID: phone.owner, kind: .attachMemoryMedia
        ).first)
        try await phone.remove(photos[0], from: memoryID)
        try await phone.drain()
        try await phone.queue.rewrite([refused.operation.id: #require(refused.requestData)], discarding: [])
        await phone.server.refuseMorePhotos(nil)
        await phone.model.sendAgain(memoryID)
        try await phone.drain(.manualRefresh)

        #expect(await phone.server.everShown == [photos[1]])
        #expect(try await phone.isIdle())
    }

    /// How a removal from an earlier build left the queue, or didn't.
    enum Ending: CaseIterable {
        case done, givenUpAfterAMonth, stoppedByAFullPhone
    }

    /// Earlier builds left the photo in the write, and only the removal to say it.
    @Test(arguments: Ending.allCases)
    func aRemovalFromAnEarlierBuildStillCounts(ending: Ending) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        #expect(await phone.add(phone.twoPhotos(), to: memoryID))
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        await phone.server.refuse(ending == .givenUpAfterAMonth ? Self.internalError : MemoryRefusalTests.tooMany)
        try await phone.drain()
        let removal = SyncClientOperation(clientID: UUID(), clientSequence: 99)
        try await phone.queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: phone.owner, operation: removal, operationKind: .removeMemoryMedia,
            idempotencyScope: "memory-media", requestData: JSONEncoder().encode(
                RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: photos[0])
            )
        ))
        await phone.server.refuse(nil)
        switch ending {
        case .done:
            try await phone.drain()
        case .givenUpAfterAMonth:
            try await phone.queue.markSending(clientOperationID: removal.id, at: Date())
            try await phone.queue.markUnconfirmed(clientOperationID: removal.id, at: Date())
        case .stoppedByAFullPhone:
            try await phone.drain(through: HookedPendingStore(phone.queue, isFull: true))
        }
        try await phone.loseHistory(of: memoryID)
        await phone.model.sendAgain(memoryID)
        #expect(phone.model.record(for: memoryID)?.snapshot.media.contains { $0.memoryMediaID == photos[0] } == false)
        try await phone.drain(.manualRefresh)

        #expect(await phone.server.memories[memoryID]?.memoryMediaIDs == [photos[1]])
        #expect(await phone.server.everShown == [photos[1]])
        #expect(phone.model.notSentMemoryIDs.isEmpty)
    }
}
