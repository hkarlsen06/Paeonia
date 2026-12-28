import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// A memory the server refuses for good says "Not sent" and loses nothing: it stays on the phone until
/// the person sends it again or deletes it. Everything else that stops a write only waits.
@MainActor
struct MemoryRefusalTests {
    nonisolated static let tooMany = PaeoniaConvexError.server(code: "23514", message: "too many photos in a memory")
    nonisolated static let uploadGone = PaeoniaConvexError.server(
        code: "42501", message: "media upload reservation is not available"
    )

    @Test func aRefusedNewMemorySaysSoAndIsSentAgainAsTheSameWrite() async throws {
        let phone = try await RefusalPhone()
        await phone.server.refuse(Self.tooMany)
        let memoryID = try await phone.saveMemory()

        try await phone.drain()
        try await phone.drain()

        #expect(phone.model.notSentMemoryIDs == [memoryID])
        #expect(phone.model.record(for: memoryID)?.snapshot.title == "Lake")
        #expect(await phone.server.creates.count == 1)
        #expect(try await phone.queue.nextPendingOperationDate(ownerUserID: phone.owner, now: Date()) == nil)

        await phone.server.refuse(nil)
        await phone.model.sendAgain(memoryID)
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        try await phone.drain()

        let creates = await phone.server.creates
        #expect(creates.count == 2)
        #expect(creates.first == creates.last)
        #expect(try await phone.isIdle())
    }

    /// The server may take any of these later, and nobody can do anything about them on the card.
    @Test(arguments: [
        PaeoniaConvexError.server(code: "53300", message: "too many requests: memoryCreate"),
        .server(code: "42501", message: "active entitled couple access is required"),
        .server(code: "42501", message: "verified encryption required"),
        .server(code: "XX000", message: "internal error"),
        .http(status: 503, body: ""), .notAuthenticated,
    ])
    func whatMayStillGetThroughOnlyWaits(error: PaeoniaConvexError) async throws {
        try await expectOnlyWaiting(for: error)
    }

    @Test func aMemorySavedOfflineOrWithoutTheKeyOnlyWaits() async throws {
        try await expectOnlyWaiting(for: URLError(.notConnectedToInternet))
        try await expectOnlyWaiting(for: ContentProtectionError.missingKey)
    }

    private func expectOnlyWaiting(for error: any Error) async throws {
        let phone = try await RefusalPhone()
        await phone.server.refuse(error)
        let memoryID = try await phone.saveMemory()

        try await phone.drain()

        #expect(phone.model.notSentMemoryIDs.isEmpty)
        let waiting = try await phone.queue.inFlightOperations(ownerUserID: phone.owner, kind: .createMemory)
        #expect(waiting.map(\.status) == [.failedRetryable])
        await phone.server.refuse(nil)
        try await phone.drain(.manualRefresh)
        #expect(await phone.server.memories.keys.contains(memoryID))
    }

    /// The person shortens the title and adds a place. The encryption never seals another text for the
    /// same operation ID, so the edited memory has a new one, and it goes up once, as it is now.
    @Test func anEditedRefusedMemoryIsSentOnceAsItIsNow() async throws {
        let phone = try await RefusalPhone()
        await phone.server.refuse(Self.tooMany)
        let memoryID = try await phone.saveMemory(photos: 2)
        try await phone.drain()
        await phone.server.refuse(nil)
        let before = try #require(phone.model.record(for: memoryID))
        let place = MemoryPlace(name: "Lake", latitude: 60, longitude: 10, city: nil, countryCode: nil)
        let photo = try #require(before.snapshot.media.first)

        let result = await phone.model.saveEdits(MemoryEdit(
            existingDescriptions: [photo.mediaAssetID: "Two people by a lake"], base: before, title: "L",
            date: "2026-07-01", note: "Cold", newMedia: [], removedMedia: [], place: place
        ))
        #expect(result.isSaved)
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        let shown = try #require(phone.model.record(for: memoryID)?.snapshot)
        try await phone.drain()

        let creates = await phone.server.creates
        let sent = try #require(creates.last)
        #expect(creates.count == 2)
        #expect(sent.operationID != creates[0].operationID)
        #expect(sent.payload.memoryID == memoryID)
        #expect([sent.payload.title, sent.payload.memoryDate, sent.payload.noteBody] == ["L", "2026-07-01", "Cold"])
        #expect(sent.payload.place == place)
        #expect(await phone.server.changes == 0)
        // The description is sealed for the upload, so that photo goes up again under an id of its own.
        #expect(sent.payload.mediaAssetIDs.first != photo.mediaAssetID)
        #expect(sent.payload.mediaAssetIDs.last == before.snapshot.visibleMediaAssetIDs.last)
        #expect(sent.payload.mediaAssetIDs == shown.visibleMediaAssetIDs)
        #expect(await phone.uploads.texts[sent.payload.mediaAssetIDs[0]] == "Two people by a lake")
        #expect(await phone.images.cachedMediaAssetIDs.contains(sent.payload.mediaAssetIDs[0]))
        #expect(try await phone.isIdle())
        #expect(phone.sealedCopies.isEmpty)
    }

    @Test func whatWaitsForARefusedMemoryGoesRightAfterIt() async throws {
        let phone = try await RefusalPhone()
        await phone.server.refuse(PaeoniaConvexError.server(code: "XX000", message: "internal error"))
        let memoryID = try await phone.saveMemory()
        let base = try #require(phone.model.record(for: memoryID))
        #expect(await phone.model.saveEdits(MemoryEdit(
            base: base, title: "Lake", date: base.snapshot.memoryDate, note: "Cold water",
            newMedia: MemoryDraftMedia.photos([makeMemoryTestImageData(color: .systemPink)]), removedMedia: [],
            place: nil
        )).isSaved)
        try await phone.comment(on: memoryID)
        await phone.chat.setSendError(
            PaeoniaConvexError.server(code: "42501", message: "active entitled memory access is required")
        )
        try await phone.drain()
        await phone.server.refuse(Self.tooMany)
        try await phone.drain(.manualRefresh)

        #expect(phone.model.notSentMemoryIDs == [memoryID])
        // Nothing asks for another run while they wait, and nothing sends them.
        #expect(try await phone.queue.nextPendingOperationDate(ownerUserID: phone.owner, now: Date()) == nil)
        let tries = await phone.chat.createCallCount
        try await phone.drain(.manualRefresh)
        #expect(await phone.chat.createCallCount == tries)
        #expect(await phone.server.attaches.isEmpty)

        await phone.server.refuse(nil)
        await phone.chat.setSendError(nil)
        await phone.model.sendAgain(memoryID)
        try await phone.drain()

        #expect(await phone.chat.createCallCount == tries + 1)
        #expect(try await phone.queue.inFlightOperations(
            ownerUserID: phone.owner, kind: .createChatThreadWithMessage
        ).isEmpty)
        #expect(await phone.server.attaches.count == 1)
        #expect(await phone.server.creates.last == phone.server.creates.first)
    }

    @Test func deletingAMemoryTheServerNeverHadFinishesOnTheRefusalPhone() async throws {
        let phone = try await RefusalPhone()
        await phone.server.refuse(Self.tooMany)
        let video = try phone.makeVideo()
        let memoryID = try await phone.saveMemory(video: video)
        try await phone.drain()
        #expect(FileManager.default.fileExists(atPath: video.fileURL.path))

        await phone.model.deleteMemory(try #require(phone.model.record(for: memoryID)))
        try await phone.drain()

        #expect(try await phone.isIdle())
        #expect(phone.model.record(for: memoryID) == nil)
        #expect(try await phone.records.load(ownerUserID: phone.owner, memoryID: memoryID) == nil)
        #expect(!FileManager.default.fileExists(atPath: video.fileURL.path))
        #expect(await phone.server.hides == 0)
        #expect(phone.sealedCopies.isEmpty)
    }

    /// The refused title also carried a new date. The shorter title must not lose it.
    @Test func aRefusedChangeSaysSoAndANewerOneTakesItsPlace() async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        await phone.server.refuse(Self.tooMany)
        #expect(await phone.edit(memoryID, title: "Long title", date: "2026-07-01"))
        try await phone.drain()

        #expect(phone.model.notSentMemoryIDs == [memoryID])
        #expect(phone.model.record(for: memoryID)?.snapshot.title == "Long title")

        await phone.server.refuse(nil)
        #expect(await phone.edit(memoryID, title: "Short", date: "2026-07-01"))
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        try await phone.drain()

        let sent = try #require(await phone.server.updates.last)
        #expect([sent.title, sent.memoryDate, sent.baseTitle, sent.baseMemoryDate]
            == ["Short", "2026-07-01", "Lake", "2026-06-30"])
        #expect(sent.expectedRevision == 1)
        #expect(await phone.server.updates.count == 2)
        #expect(try await phone.isIdle())
    }

    /// The server deletes an upload nothing has used for a week. Repeating it can never work.
    @Test func aPhotoTheServerNoLongerHasGoesUpAgainUnderNewIDs() async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        await phone.uploads.refuse(Self.uploadGone)
        #expect(await phone.edit(memoryID, title: "Lake", date: "2026-06-30", video: try phone.makeVideo()))
        try await phone.drain()
        #expect(phone.model.notSentMemoryIDs == [memoryID])
        let first = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMediaAssetIDs.first)

        await phone.uploads.refuse(nil)
        await phone.model.sendAgain(memoryID)
        let second = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMediaAssetIDs.first)
        try await phone.drain()

        #expect(second != first)
        #expect(await phone.uploads.texts.keys.contains(second))
        // Once as it was, once by itself under new IDs, and once more when the person asks.
        #expect(await phone.uploads.tries == 3)
        #expect(await phone.server.attaches.map(\.mediaAssetIDs) == [[second]])
        #expect(try await phone.isIdle())
    }

    @Test func photosRemovedFromARefusedChangeAreGoneWithTheMark() async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        await phone.uploads.refuse(Self.tooMany)
        let video = try phone.makeVideo()
        #expect(await phone.edit(memoryID, title: "Lake", date: "2026-06-30", video: video))
        try await phone.drain()
        let refused = try #require(phone.model.record(for: memoryID))

        #expect(await phone.model.saveEdits(MemoryEdit(
            base: refused, title: "Lake", date: "2026-06-30", note: "Cold water", newMedia: [],
            removedMedia: refused.snapshot.visibleMedia, place: nil
        )).isSaved)
        try await phone.drain()

        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(await phone.server.attaches.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: video.fileURL.path))
        #expect(try await phone.isIdle())
    }

    @Test func aMemoryThePartnerDeletedTakesItsMarkAlong() async throws {
        let phone = try await RefusalPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.drain()
        await phone.server.refuse(Self.tooMany)
        #expect(await phone.edit(memoryID, title: "Long title", date: "2026-06-30"))
        try await phone.drain()
        #expect(phone.model.notSentMemoryIDs == [memoryID])

        await phone.server.partnerDeletes(memoryID)
        let place = MemoryPlace(name: "Lake", latitude: 60, longitude: 10, city: nil, countryCode: nil)
        #expect(await phone.model.setPlace(place, forMemory: memoryID))
        try await phone.drain()

        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(phone.model.record(for: memoryID) == nil)
        let refused = try await phone.queue.refusedOperations(ownerUserID: phone.owner, kind: .updateMemory)
        #expect(refused.isEmpty)
    }

    /// A phone with no room left. Nothing is half queued, and the memory and its mark stay.
    @Test func sendingAgainThatCannotBeSavedChangesNothing() async throws {
        let owner = UUID()
        let couple = UUID()
        let records = FailingMemoryRecordStore()
        let queue = InMemoryPendingSyncOperationRepository()
        let model = MemoriesViewModel(
            memoryService: MemoryDataService(memoryStore: records, pendingOperationStore: queue),
            operationProvider: MemoryTestOperationProvider(), mediaImageCache: nil, imageProvider: nil,
            draftStore: makeIsolatedMemoryDraftStore()
        )
        await model.configure(currentUserID: owner, coupleID: couple)
        #expect(await model.createMemory(
            title: "Lake", date: "2026-06-30", note: "",
            media: MemoryDraftMedia.photos([makeMemoryTestImageData(color: .systemPink)])
        ))
        let write = try #require(try await queue.inFlightOperations(ownerUserID: owner, kind: .createMemory).first)
        try await queue.markRefused(
            clientOperationID: write.operation.id, errorDescription: MemoryRefusal.upload.rawValue, at: Date()
        )
        await model.load()
        let before = model.timeline
        let memoryID = try #require(model.notSentMemoryIDs.first)

        await records.failWrites(true)
        await model.sendAgain(memoryID)

        #expect(model.notice == .createFailed)
        #expect(model.notSentMemoryIDs == [memoryID])
        #expect(model.timeline == before)
        let kept = try await queue.refusedOperations(ownerUserID: owner, kind: .createMemory)
        #expect(kept.map(\.requestData) == [write.requestData])
        #expect(try await queue.inFlightOperations(ownerUserID: owner, kind: .createMemory).isEmpty)
    }
}
