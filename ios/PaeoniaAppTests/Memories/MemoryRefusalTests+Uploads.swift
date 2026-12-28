import Foundation
import Testing
@testable import PaeoniaApp

/// A photo goes up before the write that names it, so the server can have one without the other.
extension MemoryRefusalTests {
    private static let internalError = PaeoniaConvexError.server(code: "XX000", message: "internal error")

    /// The photo went up, and the server refused the write that names it. "Try again" repeats the upload,
    /// so it must send the same sealed bytes.
    @Test(arguments: [false, true])
    func tryingAgainKeepsThePhotosThatAlreadyWentUp(added: Bool) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory(photos: added ? 0 : 1)
        if added { try await phone.drain() }
        await phone.server.refuse(Self.tooMany)
        if added { #expect(await phone.addPhoto(to: memoryID)) }
        try await phone.drain()
        #expect(phone.model.notSentMemoryIDs == [memoryID])
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMediaAssetIDs)

        await phone.server.refuse(nil)
        await phone.model.sendAgain(memoryID)
        try await phone.drain()

        #expect(photos.count == 1)
        #expect(await phone.server.photos[memoryID] == Set(photos))
        #expect(await phone.uploads.texts.count == 1)
        #expect(try await phone.isIdle())
        #expect(phone.sealedCopies.isEmpty)
    }

    /// A phone restored from a backup has the queue without the sealed copies, so the server refuses the
    /// repeated upload. Only the answer to the write itself says that the photo is in the memory.
    @Test(arguments: [false, true])
    func aRefusedRepeatOfAnUploadIsNoPhotoInTheMemory(arrived: Bool) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        if arrived { await phone.server.loseNextPhotoAnswer() } else { await phone.server.refuse(Self.internalError) }
        #expect(await phone.addPhoto(to: memoryID))
        try await phone.drain()
        for copy in phone.sealedCopies { try FileManager.default.removeItem(at: copy) }

        await phone.server.refuse(nil)
        try await phone.drain(.manualRefresh)

        #expect(await phone.server.photos[memoryID]?.count == 1)
        #expect(await phone.server.attaches.count == 1)
        #expect(try await phone.isIdle())
    }

    /// The person describes a photo that waits. The edit goes on without the description when the server
    /// refuses the photo, and the description goes up with the photo later.
    @Test func aDescriptionWrittenBeforeThePhotoIsRefusedGoesWithIt() async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        #expect(await phone.addPhoto(to: memoryID))
        let base = try #require(phone.model.record(for: memoryID))
        let photo = try #require(base.snapshot.media.first)
        #expect(await phone.model.saveEdits(MemoryEdit(
            existingDescriptions: [photo.mediaAssetID: "Two people by a lake"], base: base, title: "Lake",
            date: base.snapshot.memoryDate, note: "Cold water", newMedia: [], removedMedia: [], place: nil
        )).isSaved)
        await phone.server.refuseMorePhotos(Self.tooMany)
        try await phone.drain()
        #expect(phone.model.notSentMemoryIDs == [memoryID])

        await phone.server.refuseMorePhotos(nil)
        await phone.model.sendAgain(memoryID)
        #expect(phone.model.record(for: memoryID)?.snapshot.media.first?.accessibilityText == "Two people by a lake")
        try await phone.drain()

        let sent = try #require(await phone.server.attaches.first?.mediaAssetIDs.first)
        #expect(await phone.uploads.texts[sent] == "Two people by a lake")
        #expect(try await phone.isIdle())
    }

    /// The photo went up, and the phone was offline for more than a week before the memory did.
    @Test(arguments: [false, true])
    func anUploadTheServerDeletedGoesUpAgainWithoutAMark(added: Bool) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory(photos: added ? 0 : 1)
        if added { try await phone.drain() }
        await phone.server.refuse(Self.internalError)
        if added { #expect(await phone.addPhoto(to: memoryID)) }
        let first = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMediaAssetIDs.first)
        try await phone.drain()
        await phone.uploads.deleteUnused()

        await phone.server.refuse(nil)
        try await phone.drain(.manualRefresh)

        #expect(phone.model.notSentMemoryIDs.isEmpty)
        let sent = try #require(await phone.server.photos[memoryID])
        #expect(sent.count == 1)
        #expect(!sent.contains(first))
        #expect(Set(await phone.images.cachedMediaAssetIDs).isSuperset(of: sent))
        #expect(try await phone.isIdle())
        #expect(phone.sealedCopies.isEmpty)
    }
    /// The memory on the phone can lack a photo or video that waits, and nobody removed it. The upload is
    /// refused for good, or the server no longer has it and the phone renews it once by itself.
    @Test(arguments: [false, true])
    func aWaitingVideoThatTheMemoryLacksIsNeverTakenForRemoved(isUploadGone: Bool) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        let video = try phone.makeVideo()
        #expect(await phone.edit(memoryID, title: "Lake", date: "2026-06-30", video: video))
        try await phone.loseHistory(of: memoryID)
        await phone.uploads.refuse(isUploadGone ? Self.uploadGone : Self.tooMany)
        try await phone.drain()

        #expect(phone.model.notSentMemoryIDs == [memoryID])
        #expect(await phone.uploads.tries == (isUploadGone ? 2 : 1))
        #expect(try await phone.queue.nextPendingOperationDate(ownerUserID: phone.owner, now: Date()) == nil)
        #expect(FileManager.default.fileExists(atPath: video.fileURL.path))

        await phone.uploads.refuse(nil)
        await phone.model.sendAgain(memoryID)
        let shown = try #require(phone.model.record(for: memoryID)?.snapshot)
        #expect(shown.visibleMedia.map(\.kind) == [.video])
        #expect(shown.visibleMemoryMediaIDs == shown.visibleMedia.map(\.memoryMediaID))
        #expect(FileManager.default.fileExists(atPath: video.fileURL.path))
        try await phone.drain()

        #expect(await phone.server.photos[memoryID] == Set(shown.visibleMediaAssetIDs))
        #expect(try await phone.isIdle())
        #expect(phone.sealedCopies.isEmpty)
    }

    /// The write that sends the video has nothing left to send, so nothing was refused.
    @Test(arguments: [tooMany, uploadGone])
    func aVideoRemovedWhileItsUploadIsRefusedLeavesNoMark(refusal: PaeoniaConvexError) async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        let video = try phone.makeVideo()
        #expect(await phone.edit(memoryID, title: "Lake", date: "2026-06-30", video: video))
        await phone.uploads.refuse(refusal) { [phone] in await phone.removePhotos(from: memoryID, count: 1) }
        try await phone.drain()

        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(await phone.uploads.tries == 1)
        #expect(!FileManager.default.fileExists(atPath: video.fileURL.path))
        #expect(try await phone.isIdle())
    }

    /// Both photos went up before the server refused the memory, and it goes again with one of them.
    @Test func theSealedCopiesOfARemovedPhotoGoOnceTheMemoryIsSent() async throws {
        let phone = try await RefusalPhone()
        await phone.server.refuse(Self.tooMany)
        let memoryID = try await phone.saveMemory(photos: 2)
        try await phone.drain()
        await phone.server.refuse(nil)
        await phone.removePhotos(from: memoryID, count: 1)
        try await phone.drain()

        #expect(await phone.server.photos[memoryID]?.count == 1)
        #expect(try await phone.isIdle())
        #expect(phone.sealedCopies.isEmpty)
    }
}
