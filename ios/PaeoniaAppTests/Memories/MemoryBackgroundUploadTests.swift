import Foundation
import Synchronization
import Testing
import UIKit
@testable import PaeoniaApp

/// Memories whose photos and films iOS sends while the app is paused or closed. The store, the queue, the encryption
/// and the uploader are the app's own. `Carrier` stands in for iOS, and the servers are stubs.
@MainActor
struct MemoryBackgroundUploadTests {
    @Test func aMemoryArrivesWholeWhenAllOfItsFilesAreThere() async throws {
        let phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory(photos: 2, video: phone.app.makeVideo())
        try await phone.push()

        #expect(phone.carrier.began.count == 3)
        #expect(await phone.server.creates.isEmpty)
        #expect(try await phone.queued(.createMemory).map(\.hasFailedAttempt) == [false])

        phone.carrier.finish(phone.carrier.began[0], phone.stored)
        try await phone.push()
        #expect(await phone.server.creates.isEmpty)

        let next = try phone.relaunched()
        try await next.push()
        #expect(await phone.server.photos[memoryID]?.count == 3)
        #expect(next.carrier.began.isEmpty)
        #expect(try await phone.app.isIdle())
    }

    /// The server takes 100 files that nothing uses yet and 300 an hour, and a memory can have 500. The app may be
    /// closed after every round.
    @Test func aLargeMemoryGoesInRounds() async throws {
        var phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory(photos: 120)
        for round in [50, 50, 20] {
            try await phone.push()
            #expect(phone.carrier.began.count == round)
            #expect(await phone.server.creates.isEmpty)
            #expect(try await phone.nextRun() == nil)
            phone = try phone.relaunched()
        }
        try await phone.push()

        #expect(await phone.server.photos[memoryID]?.count == 120)
        #expect(await phone.server.creates.count == 1)
        // No round asks again about the files of the ones before.
        #expect(phone.media.finalizations.count == 120)
        #expect(try await phone.app.isIdle())
    }

    /// iOS wakes the app for seconds. Films wait for each other, so that the room each one takes is counted.
    @Test func photosGoToTheServerThreeAtATimeAndFilmsAlone() async throws {
        var phone = try await SendingPhone()
        _ = try await phone.saveMemory(photos: 9)
        let photos = Crowd(phone.uploads)
        phone.uploads = photos
        try await phone.push()
        #expect(photos.most == 3)
        #expect(phone.carrier.began.count == 9)

        phone.finishAll()
        photos.most = 0
        try await phone.push()
        #expect(photos.most == 3)
        #expect(await phone.server.creates.count == 1)

        let films = try (0 ..< 3).map { _ in MemoryDraftMedia(content: .video(try phone.app.makeVideo())) }
        _ = try await phone.saveMemory(films)
        photos.most = 0
        try await phone.push()
        #expect(photos.most == 1)
        #expect(phone.carrier.began.count == 12)
    }

    /// An earlier version sent them, so nothing on the phone says so. The phone asks once, not in every round.
    @Test func theServerIsAskedOnceAboutFilesItHasAlready() async throws {
        let phone = try await SendingPhone()
        phone.media.reservesFinalizedAsset = true
        let memoryID = try await phone.saveMemory(photos: 3)
        await phone.server.loseNextAnswer()
        try await phone.push()
        try await phone.push(.manualRefresh)
        #expect(phone.media.requestLabels.count { $0 == "mutation media:create_pending_media_upload" } == 3)
        #expect(phone.carrier.began.isEmpty)
        #expect(await phone.server.photos[memoryID]?.count == 3)
        #expect(try await phone.app.isIdle())
    }

    /// Something else is on its way and leaves no room. The memory has none of its own files to wait for.
    @Test func aMemoryStartsWhenThereIsRoom() async throws {
        let phone = try await SendingPhone()
        let film = try phone.sendFilm(of: 60_000_000)
        let memoryID = try await phone.saveMemory(photos: 2)
        try await phone.push()
        #expect(phone.carrier.began.map(\.operation) == [film])
        #expect(try await phone.nextRun() == nil)

        phone.carrier.finish(film, phone.stored)
        try await phone.push()
        #expect(phone.carrier.began.count == 3)
        phone.finishAll()
        try await phone.push()
        #expect(await phone.server.photos[memoryID]?.count == 2)
    }

    /// What waits for something that was deleted takes up no room for long. The server has let go of it after an hour.
    @Test func filesThatNobodyComesForTakeNoRoom() async throws {
        let phone = try await SendingPhone()
        for _ in 0 ..< 50 { phone.carrier.finish(try phone.sendFilm(of: 1_000), phone.stored) }
        phone.clock.advance(by: 3_601)
        _ = try await phone.saveMemory(photos: 5)
        try await phone.push()
        #expect(phone.carrier.began.count == 55)
    }

    /// Photos in comments on a large memory arrive before it, and take up the room while they wait for it.
    @Test func aMemoryIsNeverStuckBehindWhatWaitsForIt() async throws {
        let phone = try await SendingPhone()
        for _ in 0 ..< 50 { phone.carrier.finish(try phone.sendFilm(of: 1_000), phone.stored) }
        let memoryID = try await phone.saveMemory(photos: 2)
        for sent in [51, 52] {
            try await phone.push()
            #expect(phone.carrier.began.count == sent)
            phone.carrier.finish(phone.carrier.began[sent - 1], phone.stored)
        }
        try await phone.push()
        #expect(await phone.server.photos[memoryID]?.count == 2)
    }

    enum Ending: CaseIterable { case dataLimit, cutOffThreeTimes }

    /// Three films that share a slow connection can all be too late, and one alone gets there. A photo is no trouble.
    @Test func filmsGoOneByOneAfterACut() async throws {
        let phone = try await SendingPhone()
        let films = try (0 ..< 3).map { _ in MemoryDraftMedia(content: .video(try phone.app.makeVideo(of: 6_000_000))) }
        let memoryID = try await phone.saveMemory(films)
        try await phone.push()
        #expect(phone.carrier.began.count == 3)
        phone.clock.advance(by: 900)
        for film in phone.carrier.began { phone.carrier.finish(film, .refused(status: 408, body: "")) }
        try await phone.push()

        for sent in 4 ... 6 {
            try await phone.push(.manualRefresh)
            #expect(phone.carrier.began.count == sent)
            phone.carrier.finish(phone.carrier.began[sent - 1], phone.stored)
        }
        try await phone.push(.manualRefresh)
        #expect(await phone.server.photos[memoryID]?.count == 3)
    }

    /// Three cuts end a film. One each for three films says only that the connection is slow.
    @Test func cutsCountForEachFilm() async throws {
        let phone = try await SendingPhone()
        let films = try (0 ..< 3).map { _ in MemoryDraftMedia(content: .video(try phone.app.makeVideo(of: 6_000_000))) }
        let memoryID = try await phone.saveMemory(films)
        try await phone.push()
        let first = phone.carrier.began
        phone.clock.advance(by: 900)
        for film in first { phone.carrier.finish(film, .refused(status: 408, body: "")) }
        try await phone.push()
        for index in 0 ..< 3 {
            for isThere in [false, true] {
                try await phone.push(.manualRefresh)
                let film = try #require(phone.carrier.began.last)
                #expect(film.asset == first[index].asset)
                phone.clock.advance(by: 900)
                phone.carrier.finish(film, isThere ? phone.stored : .refused(status: 408, body: ""))
                if !isThere { try await phone.push() }
            }
        }
        try await phone.push(.manualRefresh)
        #expect(phone.app.model.notSentMemoryIDs.isEmpty)
        #expect(await phone.server.photos[memoryID]?.count == 3)
    }

    /// It used to try forever. The partner gets nothing of a memory that isn't whole.
    @Test(arguments: Ending.allCases, [false, true])
    func aMemoryWhoseFilmDoesNotGetThroughShowsAsNotSent(ending: Ending, isAdded: Bool) async throws {
        let phone = try await SendingPhone()
        let video = try phone.app.makeVideo()
        let memoryID = try await phone.saveMemory(photos: isAdded ? 0 : 1, video: isAdded ? nil : video)
        if isAdded {
            try await phone.push()
            #expect(try await phone.edit(memoryID, title: "Lake", date: "2026-06-30", video: video))
        }
        let files = isAdded ? 1 : 2
        for tries in 1...(ending == .dataLimit ? 1 : 3) {
            #expect(phone.app.model.notSentMemoryIDs.isEmpty)
            try await phone.push(.manualRefresh)
            #expect(phone.carrier.began.count == files * tries)
            phone.clock.advance(by: 300)
            for operation in Set(phone.carrier.began.map(\.operation)) {
                switch ending {
                case .dataLimit: phone.carrier.finish(operation, phone.brokeOff, sent: 50_000_000)
                case .cutOffThreeTimes: phone.carrier.finish(operation, .refused(status: 408, body: ""))
                }
            }
            // A file is missing, so there is nothing to ask the server, which may be out of reach.
            await phone.server.goAway()
            try await phone.push()
            await phone.server.comeBack()
        }

        #expect(phone.app.model.notSentMemoryIDs == [memoryID])
        #expect(await phone.server.photos[memoryID, default: []].isEmpty)
        #expect(phone.app.model.record(for: memoryID)?.snapshot.visibleMedia.count == files)
        #expect(FileManager.default.fileExists(atPath: video.fileURL.path))

        let before = phone.carrier.began
        try await phone.sendAgain(memoryID)
        try await phone.push()
        #expect(Set(phone.carrier.began.dropFirst(before.count).map(\.asset)) == Set(before.map(\.asset)))
        phone.finishAll()
        try await phone.push()
        #expect(await phone.server.photos[memoryID]?.count == files)
        #expect(phone.app.model.notSentMemoryIDs.isEmpty)
        #expect(try await phone.app.isIdle())
    }

    /// What ends the wait starts the next run. A retry date would start one empty run after another until then.
    @Test func whatThePersonDoesMeanwhileGoesAfterTheFiles() async throws {
        let phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory(photos: 1)
        try await phone.push()
        #expect(try await phone.edit(memoryID, title: "Loch", date: "2026-07-01"))
        #expect(try await phone.addPhoto(to: memoryID))
        #expect(try await phone.edit(memoryID, title: "Loch Ness", date: "2026-07-01"))
        try await phone.comment(on: memoryID)
        try await phone.push()
        #expect(phone.carrier.began.count == 1)
        #expect(await phone.server.updates.isEmpty)
        #expect(await phone.app.chat.createCallCount == 0)
        #expect(try await phone.nextRun() == nil)

        phone.finishAll()
        try await phone.push()
        #expect(await phone.server.updates.map(\.title) == ["Loch"])
        #expect(await phone.app.chat.createCallCount == 1)
        #expect(phone.carrier.began.count == 2)
        #expect(await phone.server.attaches.isEmpty)
        #expect(try await phone.nextRun() == nil)

        phone.finishAll()
        try await phone.push()
        #expect(await phone.server.photos[memoryID]?.count == 2)
        #expect(await phone.server.updates.map(\.title) == ["Loch", "Loch Ness"])
        #expect(try await phone.app.isIdle())
    }

    /// Nobody has seen a memory that only has files on their way. The person can also delete it at the moment its
    /// send starts, and then both are in the queue.
    @Test(arguments: [false, true])
    func aMemoryDeletedOnItsWayIsNeverSent(isBothQueued: Bool) async throws {
        let phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory(photos: 1, video: phone.app.makeVideo())
        try await phone.push()
        if isBothQueued {
            try await phone.queueDeletion(of: memoryID)
        } else {
            try await phone.delete(try #require(phone.app.model.record(for: memoryID)))
        }
        try await phone.push()

        #expect(try await phone.app.isIdle())
        #expect(phone.app.sealedCopies.isEmpty)
        phone.finishAll()
        try await phone.push()
        #expect(await phone.server.creates.isEmpty)
        #expect(await phone.server.hides == 0)
    }

    @Test func aPhotoRemovedOnItsWayIsNotInTheMemory() async throws {
        let phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory(photos: 2)
        let photo = try #require(phone.app.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs.first)
        try await phone.push()
        try await phone.remove(photo, from: memoryID)
        try await phone.push()
        #expect(try await phone.nextRun() == nil)

        phone.finishAll()
        try await phone.push()
        #expect(await phone.server.photos[memoryID]?.count == 1)
        #expect(await !phone.server.everShown.contains(photo))
        #expect(try await phone.app.isIdle())
    }

    /// The person changed their mind about the film that takes so long. What is there already goes without it.
    @Test(arguments: [false, true], [false, true])
    func aRemovedFilmHoldsNothingUp(isAdded: Bool, isPhotoThere: Bool) async throws {
        let phone = try await SendingPhone()
        let media = MemoryDraftMedia.photos([makeMemoryTestImageData(color: .systemPink)])
            + [MemoryDraftMedia(content: .video(try phone.app.makeVideo()))]
        let memoryID = try await phone.saveMemory(isAdded ? [] : media)
        if isAdded {
            try await phone.push()
            #expect(try await phone.add(media, to: memoryID))
        }
        try await phone.push()
        #expect(phone.carrier.began.count == 2)
        let shown = try #require(phone.app.model.record(for: memoryID)?.snapshot.visibleMedia)
        let film = try #require(shown.first { $0.kind == .video })
        let photo = try #require(phone.carrier.began.first { $0.asset != film.mediaAssetID })
        if isPhotoThere { phone.carrier.finish(photo, phone.stored) }
        try await phone.remove(film.memoryMediaID, from: memoryID)
        try await phone.push()

        #expect(phone.carrier.stopped == [film.mediaAssetID])
        if !isPhotoThere {
            #expect(await phone.server.photos[memoryID, default: []].isEmpty)
            phone.carrier.finish(photo, phone.stored)
            try await phone.push()
        }
        #expect(await phone.server.photos[memoryID] == [photo.asset])
        #expect(await !phone.server.everShown.contains(film.memoryMediaID))
        #expect(phone.carrier.began.count == 2)
        #expect(try await phone.app.isIdle())
    }

    enum Trouble: CaseIterable { case filmCutOff, callFailed, appClosedInTheMiddle }

    /// The first try went wrong, so the memory counts as tried. It goes only with all of its files, and one of them
    /// never got there, so the server can't have it.
    @Test(arguments: Trouble.allCases)
    func aDeletedMemoryStaysOnThePhoneAlsoAfterAFailure(trouble: Trouble) async throws {
        let phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory(photos: 1, video: phone.app.makeVideo())
        try await phone.push()
        let film = try #require(phone.carrier.began.last)
        phone.carrier.finish(phone.carrier.began[0], phone.stored)
        switch trouble {
        case .filmCutOff:
            phone.clock.advance(by: 300)
            phone.carrier.finish(film, .refused(status: 408, body: ""))
        case .callFailed:
            phone.media.refuseNextFinalization(code: "P0001", message: "too busy")
            phone.carrier.finish(film, .lost(URLError.Code.networkConnectionLost.rawValue))
        case .appClosedInTheMiddle:
            let create = try #require(try await phone.queued(.createMemory).first)
            try await phone.app.queue.markSending(clientOperationID: create.operation.id, at: Date())
            try await phone.app.queue.resetInFlight(ownerUserID: phone.app.owner)
        }
        if trouble != .appClosedInTheMiddle { try await phone.push() }
        #expect(try await phone.queued(.createMemory).map(\.hasBeenAttempted) == [true])

        try await phone.delete(try #require(phone.app.model.record(for: memoryID)))
        for _ in 0 ..< 3 { try await phone.push() }
        phone.finishAll()
        try await phone.push()

        #expect(await phone.server.creates.isEmpty)
        #expect(await phone.server.hides == 0)
        #expect(phone.app.model.record(for: memoryID) == nil)
        #expect(phone.app.sealedCopies.isEmpty)
        #expect(try await phone.app.isIdle())
    }

    /// Without a network nobody can say whether the server has the memory. Its files stop all the same.
    @Test func theFilesOfADeletedMemoryStopWithoutANetwork() async throws {
        let phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory(photos: 1, video: phone.app.makeVideo())
        phone.media.failsReservations = true
        try await phone.push()
        #expect(phone.carrier.began.isEmpty)
        phone.media.failsReservations = false
        try await phone.push(.manualRefresh)
        #expect(phone.carrier.began.count == 2)

        phone.media.failsReservations = true
        try await phone.delete(try #require(phone.app.model.record(for: memoryID)))
        for _ in 0 ..< 2 { try await phone.push() }
        #expect(phone.carrier.stopped == Set(phone.carrier.began.map(\.asset)))
        #expect(phone.carrier.began.count == 2)

        phone.media.failsReservations = false
        try await phone.push(.manualRefresh)
        #expect(phone.carrier.began.count == 2)
        #expect(await phone.server.creates.isEmpty)
        #expect(try await phone.app.isIdle())
    }

    /// Every file is there, so the partner can have the memory although this phone never got the answer.
    @Test func aDeletedMemoryThatMayHaveArrivedIsDeletedThereToo() async throws {
        let phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory(photos: 2)
        try await phone.push()
        phone.finishAll()
        await phone.server.loseNextAnswer()
        try await phone.push()
        #expect(await phone.server.photos[memoryID]?.count == 2)

        try await phone.delete(try #require(phone.app.model.record(for: memoryID)))
        for _ in 0 ..< 2 { try await phone.push() }
        #expect(await phone.server.hides == 1)
        #expect(await phone.server.memories[memoryID]?.deletedAt != nil)
        #expect(try await phone.app.isIdle())
    }

    enum Answer: CaseIterable {
        case removedOnAnotherDevice, sealedWithEarlierKeys, sealedAgain

        var refusal: (code: String, message: String) {
            switch self {
            case .removedOnAnotherDevice: ("42501", "media upload reservation is not available")
            case .sealedWithEarlierKeys: ("42501", "media upload requires rotation from \(UUID())")
            case .sealedAgain: ("23505", "client operation replay hash mismatch")
            }
        }
    }

    /// The server has the memory, and what it says about the files doesn't show that.
    @Test(arguments: Answer.allCases)
    func aDeletionGoesWhenTheFilesSayNothing(answer: Answer) async throws {
        let phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory(photos: 2)
        try await phone.push()
        phone.finishAll()
        await phone.server.loseNextAnswer()
        try await phone.push()
        #expect(await phone.server.photos[memoryID]?.count == 2)

        phone.media.refuseReservations(code: answer.refusal.code, message: answer.refusal.message)
        try await phone.delete(try #require(phone.app.model.record(for: memoryID)))
        for _ in 0 ..< 2 { try await phone.push(.manualRefresh) }
        #expect(await phone.server.hides == 1)
        #expect(await phone.server.memories[memoryID]?.deletedAt != nil)
        #expect(try await phone.app.isIdle())
    }

    /// The film of an added photo can be large, and nobody waits for it any more.
    @Test(arguments: [false, true])
    func anAddedPhotoStopsWhenThePersonTakesItAway(byDeletingTheMemory: Bool) async throws {
        let phone = try await SendingPhone()
        let memoryID = try await phone.saveMemory()
        try await phone.push()
        #expect(try await phone.addPhoto(to: memoryID))
        try await phone.push()
        let added = try #require(phone.carrier.began.first?.asset)
        let record = try #require(phone.app.model.record(for: memoryID))
        if byDeletingTheMemory {
            try await phone.delete(record)
        } else {
            try await phone.remove(try #require(record.snapshot.visibleMemoryMediaIDs.first), from: memoryID)
        }
        try await phone.push()

        #expect(phone.carrier.stopped == [added])
        #expect(phone.carrier.began.count == 1)
        #expect(await phone.server.attaches.isEmpty)
        #expect(await phone.server.hides == (byDeletingTheMemory ? 1 : 0))
        #expect(try await phone.app.isIdle())
    }
}

/// Counts how many files the uploader has at a time.
private final class Crowd: MemoryMediaUploading {
    private let uploader: any MemoryMediaUploading
    private let count = Mutex((now: 0, most: 0))

    var most: Int {
        get { count.withLock(\.most) }
        set { count.withLock { $0.most = newValue } }
    }

    init(_ uploader: any MemoryMediaUploading) { self.uploader = uploader }

    func uploadMedia(
        _ media: MemoryUploadMedia, memoryMediaID: UUID, coupleID: UUID, reserveOperation: SyncClientOperation,
        finalizeOperation: SyncClientOperation
    ) async throws -> MemoryMediaUploadResult {
        count.withLock { $0 = ($0.now + 1, max($0.most, $0.now + 1)) }
        defer { count.withLock { $0.now -= 1 } }
        try await Task.sleep(for: .milliseconds(20))
        return try await uploader.uploadMedia(
            media, memoryMediaID: memoryMediaID, coupleID: coupleID, reserveOperation: reserveOperation,
            finalizeOperation: finalizeOperation
        )
    }
}

/// `RefusalPhone` with the app's own uploader.
@MainActor
private struct SendingPhone {
    let app: RefusalPhone
    let media: MediaUploadStub
    let carrier: Carrier
    let transfers: UploadTransfers
    let clock: UploadClock
    let stored = UploadOutcome.stored("kg2storage-id")
    let brokeOff = UploadOutcome.lost(URLError.Code.networkConnectionLost.rawValue)
    private let directory: URL
    var uploads: any MemoryMediaUploading

    var server: RefusingMemoryServer { app.server }

    init() async throws {
        let app = try await RefusalPhone()
        let media = try MediaUploadStub(alice: app.encryption, bob: app.encryption)
        media.rememberFinalizedAssets()
        try self.init(
            app: app, media: media, carrier: Carrier(),
            clock: UploadClock(), directory: app.folder.appending(path: "uploads")
        )
    }

    private init(
        app: RefusalPhone, media: MediaUploadStub, carrier: Carrier, clock: UploadClock, directory: URL
    ) throws {
        (self.app, self.media, self.carrier, self.clock, self.directory) = (app, media, carrier, clock, directory)
        transfers = UploadTransfers(directory: directory, carrier: carrier) { clock.now }
        uploads = LiveMemoryMediaUploadService(
            client: try media.makeClient(), store: EncryptedMediaUploadStore(directory: directory),
            isSignedIn: { true }
        )
    }

    /// The app starts again, and iOS tells that everything has arrived.
    func relaunched() throws -> SendingPhone {
        try SendingPhone(
            app: app, media: media, carrier: Carrier(closedWith: carrier.began, stored), clock: clock,
            directory: directory
        )
    }

    /// The app's own writes carry the couple they are for, and the queue sends no others.
    private func signedIn<Result>(_ act: () async throws -> Result) async throws -> Result {
        try await PaeoniaEncryption.$pendingIdentity.withValue(app.encryption.requireIdentity()) { try await act() }
    }

    func push(_ reason: SyncRequestReason = .localChange) async throws {
        try await signedIn {
            try await app.drain(reason, receipts: { [server] operation, _, _ in
                await server.receipt(for: operation)
            }, media: uploads, transfers: transfers)
        }
    }

    func saveMemory(photos: Int = 0, video: PreparedVideo? = nil) async throws -> UUID {
        try await signedIn { try await app.saveMemory(photos: photos, video: video) }
    }

    func saveMemory(_ media: [MemoryDraftMedia]) async throws -> UUID {
        let memoryID = UUID()
        try #require(await signedIn {
            await app.model.createMemory(
                memoryID: memoryID, title: "Lake", date: "2026-06-30", note: "Cold water", media: media
            )
        })
        return memoryID
    }

    func add(_ media: [MemoryDraftMedia], to memoryID: UUID) async throws -> Bool {
        try await signedIn { await app.add(media, to: memoryID) }
    }

    func edit(_ memoryID: UUID, title: String, date: String, video: PreparedVideo? = nil) async throws -> Bool {
        try await signedIn { await app.edit(memoryID, title: title, date: date, video: video) }
    }

    func addPhoto(to memoryID: UUID) async throws -> Bool {
        try await signedIn { await app.addPhoto(to: memoryID) }
    }

    func comment(on memoryID: UUID) async throws {
        try await signedIn { try await app.comment(on: memoryID) }
    }

    func remove(_ photo: UUID, from memoryID: UUID) async throws {
        try await signedIn { try await app.remove(photo, from: memoryID) }
    }

    func delete(_ memory: MemoryRecord) async throws {
        try await signedIn { _ = await app.model.deleteMemory(memory) }
    }

    func sendAgain(_ memoryID: UUID) async throws {
        try await signedIn { _ = await app.model.sendAgain(memoryID) }
    }

    func finishAll() {
        for operation in Set(carrier.began.map(\.operation)) { carrier.finish(operation, stored) }
    }

    func queued(_ kind: SyncPendingOperationKind) async throws -> [PendingSyncOperationSnapshot] {
        try await app.queue.inFlightOperations(ownerUserID: app.owner, kind: kind)
    }

    /// When the queue would start a run by itself.
    func nextRun() async throws -> Date? {
        try await app.queue.nextPendingOperationDate(
            ownerUserID: app.owner, now: Date(), besides: transfers.waiting
        )
    }

    /// A sealed film of something else that is on its way.
    func sendFilm(of size: Int) throws -> UUID {
        let item = MediaFileIdentity(
            id: UUID(), ownerUserID: app.owner, parentID: UUID(), reserveOperationID: UUID(),
            purpose: "thread_message", mediaType: "video"
        )
        let folder = EncryptedMediaUploadStore.folder(in: directory, owner: app.owner, id: item.id)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let errand = UploadTransfers.Errand(transfers, owner: app.owner, operation: UUID())
        _ = try errand.begin(
            .init(
                reference: EncryptedMediaReference(
                    item: item, byteSize: size, sha256: "sealed", encryptedDescriptor: "sealed"
                ),
                url: folder.appending(path: "ciphertext")
            ),
            reservation: MediaUploadReservation(
                mediaAssetID: item.id, bucket: "", storagePath: "", uploadURL: URL(string: "https://paeonia.test/upload")
            )
        )
        return errand.operation
    }

    /// The deletion alone, as when the memory was sending at that moment.
    func queueDeletion(of memoryID: UUID) async throws {
        try await app.queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: app.owner, operation: SyncClientOperation(clientID: UUID(), clientSequence: 60),
            operationKind: .hideMemory, idempotencyScope: "memory:\(memoryID.uuidString.lowercased())",
            requestData: JSONEncoder().encode(HideMemoryOperationPayload(memoryID: memoryID, expectedRevision: 1)),
            coupleID: app.couple
        ))
    }
}
