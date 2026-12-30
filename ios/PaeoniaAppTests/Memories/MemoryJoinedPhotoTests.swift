import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// The person adds photos to a visit's memory before it is sent, and their partner already has a memory of
/// that visit. The server joins the two, and every photo must reach the joined memory with its picture.
@MainActor
struct MemoryJoinedPhotoTests {
    private let phone: RefusalPhone
    private let server: VisitJoinServer
    private let partner = UUID()
    private let partnerPhoto = UUID()
    private let visitID = UUID()
    private let joinedID = UUID()

    init() async throws {
        phone = try await RefusalPhone()
        server = VisitJoinServer(
            me: phone.owner, partner: partner, coupleID: phone.couple, joinedID: joinedID, visitID: visitID,
            uploads: phone.uploads
        )
        await server.useEncryptedJoin()
        await server.seedPartner(photo: partnerPhoto)
    }

    enum Trouble: CaseIterable {
        case nothing
        /// The server joined the memories, or took the photo, and the phone never heard.
        case joinAnswerLost, photoAnswerLost
        /// The app quits with one of two adds moved, or with both moved and the waiting memory still there.
        case quitsHalfway, quitsBeforeTheEnd
        /// The photo goes up before the memory does, and again a week later.
        case photoFirst, photoFirstThenAWeekOffline
        case newKey
        /// The server refuses the photo, and the person taps "Try again".
        case refused
    }

    @Test(arguments: Trouble.allCases)
    func photosAddedBeforeTheJoinReachTheJoinedMemory(trouble: Trouble) async throws {
        let memoryID = try await phone.saveMemory(photos: 1, of: visitID)
        #expect(await phone.addPhoto(to: memoryID))
        #expect(await phone.add(phone.twoPhotos(), to: memoryID))
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        #expect(photos.count == 4)

        try await meet(trouble)
        for _ in 0 ..< 3 { try await phone.drain(.manualRefresh, to: server) }

        try await expect(photos, from: memoryID)
        #expect(await phone.uploads.tried.count >= 4)
    }

    private var receipts: OperationReceiptLookup {
        { [server] operation, _, _ in await server.receipt(for: operation) }
    }

    private func meet(_ trouble: Trouble) async throws {
        switch trouble {
        case .nothing:
            break
        case .joinAnswerLost:
            await server.loseNextCreateAnswer()
        case .photoAnswerLost:
            await server.loseNextAttachAnswer()
        case .quitsHalfway, .quitsBeforeTheEnd:
            // The note moves first, and then one of the two adds.
            try await quit(during: HookedPendingStore(
                phone.queue, enqueuesBeforeQuitting: trouble == .quitsHalfway ? 2 : .max
            ) { throw CancellationError() })
            // The rest moves without internet, and the memory shows every photo meanwhile.
            await server.refuseAttach(URLError(.notConnectedToInternet))
            try await phone.drain(.manualRefresh, to: server)
            #expect(phone.model.record(for: joinedID)?.snapshot.visibleMemoryMediaIDs.count == 5)
        case .photoFirst, .photoFirstThenAWeekOffline:
            await server.failNextCreate(PaeoniaConvexError.server(code: "XX000", message: "internal error"))
            try await phone.drain(to: server)
            #expect(await phone.uploads.texts.count == 4)
            #expect(await server.everAdded.isEmpty)
            if trouble == .photoFirstThenAWeekOffline { await phone.uploads.deleteUnused() }
        case .newKey:
            await server.refuseAttach(URLError(.notConnectedToInternet))
            try await phone.drain(to: server)
            try await loseHistory()
        case .refused:
            await server.refuseAttach(MemoryRefusalTests.tooMany)
            try await phone.drain(to: server)
            #expect(phone.model.notSentMemoryIDs == [joinedID])
            await server.refuseAttach(nil)
            await phone.model.sendAgain(joinedID)
        }
        await server.refuseAttach(nil)
    }

    /// What the run queues before that carries the couple it is for, like the app's own runs do.
    private func quit(during store: HookedPendingStore) async throws {
        await #expect(throws: CancellationError.self) {
            try await phone.drain(through: store, to: server, receipts: receipts)
        }
        await phone.model.load()
        try await phone.queue.resetInFlight(ownerUserID: phone.owner)
    }

    /// A new key clears the memories on the phone, and the server fills the joined one again.
    private func loseHistory() async throws {
        let row = try #require(await server.loadMemory(id: joinedID))
        try await phone.loseHistory(refilling: [row])
    }

    /// The memories are one now, on the server and on the phone. It has these photos of the person's once
    /// each, and what their partner had.
    private func expect(_ photos: [UUID], ever: [UUID]? = nil, from memoryID: UUID) async throws {
        #expect(await sorted(server.everAdded) == sorted(ever ?? photos))
        #expect(await sorted(server.visibleLinks(of: phone.owner)) == sorted(photos))
        #expect(await server.visiblePhotos(of: partner) == [partnerPhoto])
        #expect(await server.notes[partner]?.body == "Partner's note")
        let joined = try #require(phone.model.record(for: joinedID)?.snapshot)
        #expect(sorted(joined.visibleMemoryMediaIDs) == sorted(photos + [partnerPhoto]))
        #expect(try await phone.records.load(ownerUserID: phone.owner, memoryID: memoryID) == nil)
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(try await phone.isIdle())
    }

    /// In a fixed order, so a photo that came twice shows.
    private func sorted(_ ids: [UUID]) -> [String] { ids.map(\.uuidString).sorted() }

    /// After a month without an answer, a write leaves the line and waits for the person. The server never had
    /// the memory this one adds to, so its photo goes with the others.
    @Test func anAddThatStoppedWithoutAnAnswerMovesToo() async throws {
        let memoryID = try await phone.saveMemory(photos: 1, of: visitID)
        #expect(await phone.addPhoto(to: memoryID))
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        let add = try #require(try await phone.queue.inFlightOperations(
            ownerUserID: phone.owner, kind: .attachMemoryMedia
        ).first)
        try await phone.queue.markSending(clientOperationID: add.operation.id, at: Date())
        try await phone.queue.markUnconfirmed(clientOperationID: add.operation.id, at: Date())

        for _ in 0 ..< 2 { try await phone.drain(.manualRefresh, to: server) }

        try await expect(photos, from: memoryID)
    }

    enum Removal: CaseIterable {
        case beforeTheJoin, afterQuitting, whileItWaitsThere, whileItGoesUp, afterALostAnswer
        /// Earlier versions left the photo in the write that adds it.
        case beforeAnUpdate
    }

    /// The person removes one of two photos they added together. The other one still arrives.
    @Test(arguments: Removal.allCases)
    func aPhotoRemovedMeanwhileIsNotSentAgain(removal: Removal) async throws {
        let memoryID = try await phone.saveMemory(photos: 1, of: visitID)
        #expect(await phone.add(phone.twoPhotos(), to: memoryID))
        var photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        let removed = photos.remove(at: 1)

        switch removal {
        case .beforeTheJoin, .beforeAnUpdate:
            let add = try #require(try await phone.queue.inFlightOperations(
                ownerUserID: phone.owner, kind: .attachMemoryMedia
            ).first)
            try await phone.remove(removed, from: memoryID)
            if removal == .beforeAnUpdate {
                try await phone.queue.rewrite([add.operation.id: #require(add.requestData)], discarding: [])
            }
        case .afterQuitting:
            try await quit(during: HookedPendingStore(phone.queue) { throw CancellationError() })
            try await phone.remove(removed, from: memoryID)
        case .whileItWaitsThere:
            await server.refuseAttach(URLError(.notConnectedToInternet))
            try await phone.drain(to: server)
            try await phone.remove(removed, from: joinedID)
        case .whileItGoesUp:
            // Nothing of the memory itself is left to upload when the photo's turn comes.
            await server.refuseAttach(URLError(.notConnectedToInternet))
            try await phone.drain(to: server)
            await phone.uploads.refuse(nil) { [phone, joinedID] in
                try? await phone.remove(removed, from: joinedID)
            }
        case .afterALostAnswer:
            await server.loseNextAttachAnswer()
            try await phone.drain(to: server)
            try await phone.remove(removed, from: joinedID)
        }
        await server.refuseAttach(nil)
        for _ in 0 ..< 4 { try await phone.drain(.manualRefresh, to: server) }

        let arrived = removal == .afterALostAnswer
        try await expect(photos, ever: arrived ? photos + [removed] : nil, from: memoryID)
    }

    /// The app quits before the join is done, and the photo arrives before the join runs again. The person
    /// removes it in between, and the server deletes its file.
    @Test func aPhotoRemovedFromTheJoinedMemoryBeforeTheJoinEndsStaysAway() async throws {
        let memoryID = try await phone.saveMemory(photos: 1, of: visitID)
        #expect(await phone.addPhoto(to: memoryID))
        let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
        let add = try #require(try await phone.queue.inFlightOperations(
            ownerUserID: phone.owner, kind: .attachMemoryMedia
        ).first)
        try await quit(during: HookedPendingStore(phone.queue) { throw CancellationError() })
        await server.failNextCreate(PaeoniaConvexError.server(code: "XX000", message: "internal error"))
        try await phone.drain(.manualRefresh, to: server)
        #expect(await server.everAdded == photos)

        try await phone.remove(photos[1], from: joinedID)
        await server.failNextCreate(PaeoniaConvexError.server(code: "XX000", message: "internal error"))
        try await phone.drain(.manualRefresh, to: server)
        await phone.uploads.delete(try #require(MemoryQueuedUploads.uploads(in: add).first))
        for _ in 0 ..< 3 { try await phone.drain(.manualRefresh, to: server) }

        try await expect([photos[0]], ever: photos, from: memoryID)
    }

    /// Deleting the waiting memory after the app quit takes back the photos and the note the join had already moved.
    @Test func deletingTheWaitingMemoryAfterQuittingSendsNoPhoto() async throws {
        // The app's own writes carry the couple they are for, and a run that asks for receipts sends no others.
        try await PaeoniaEncryption.$pendingIdentity.withValue(phone.encryption.requireIdentity()) {
            let memoryID = try await phone.saveMemory(photos: 1, of: visitID)
            #expect(await phone.addPhoto(to: memoryID))
            let photos = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMemoryMediaIDs)
            try await quit(during: HookedPendingStore(phone.queue) { throw CancellationError() })

            await phone.model.deleteMemory(try #require(phone.model.record(for: memoryID)))
            for _ in 0 ..< 3 { try await phone.drain(.manualRefresh, to: server, receipts: receipts) }

            #expect(await server.everAdded == [photos[0]])
            #expect(await server.visiblePhotos(of: phone.owner).isEmpty)
            #expect(await server.notes[phone.owner] == nil)
            #expect(await server.visiblePhotos(of: partner) == [partnerPhoto])
            #expect(await !phone.uploads.tried.contains(photos[1]))
            #expect(try await phone.isIdle())
        }
    }

    /// Up to 1.1 the app queued the photo again without its picture. If it quit there and was updated, the
    /// add with the picture is still in line, and that one goes. Unless the photo is there already, because
    /// it went up before the memory did.
    @Test(arguments: [false, true])
    func anUpdateInTheMiddleOfAJoinSendsThePhotoOnce(arrived: Bool) async throws {
        let memoryID = try await phone.saveMemory(photos: 1, of: visitID)
        #expect(await phone.addPhoto(to: memoryID))
        let media = try #require(phone.model.record(for: memoryID)?.snapshot.visibleMedia)
        let create = try #require(try await phone.queue.inFlightOperations(
            ownerUserID: phone.owner, kind: .createMemory
        ).first)
        let bare = AttachMemoryMediaOperationPayload(
            memoryID: joinedID, mediaAssetIDs: [media[1].mediaAssetID], optimisticMedia: [media[1]]
        )
        let operation = VisitMemoryJoin.stableOperation(
            "attach:\(media[1].memoryMediaID)", after: create.operation, order: 0
        )
        if arrived {
            await server.failNextCreate(PaeoniaConvexError.server(code: "XX000", message: "internal error"))
            try await phone.drain(to: server)
            _ = try await server.attachMemoryMedia(bare, operation: operation)
        } else {
            try await phone.queue.enqueue(PendingSyncOperationRequest(
                ownerUserID: phone.owner, operation: operation, operationKind: .attachMemoryMedia,
                idempotencyScope: "memory-media", requestData: JSONEncoder().encode(bare)
            ))
        }

        for _ in 0 ..< 2 { try await phone.drain(.manualRefresh, to: server) }

        try await expect(media.map(\.memoryMediaID), from: memoryID)
    }

    /// A video and a Live Photo's clip are files, which the launch cleanup deletes once no write names them.
    @Test func theFilesOfAVideoAndALivePhotoStayUntilTheyArrive() async throws {
        let memoryID = try await phone.saveMemory(photos: 1, of: visitID)
        let (video, clip) = (try phone.makeVideo(), try phone.makeVideo())
        let livePhoto = MemoryDraftMedia.Content.livePhoto(makeMemoryTestImageData(color: .systemPink), motion: clip)
        #expect(await phone.add([.init(content: livePhoto), .init(content: .video(video))], to: memoryID))
        let files = [video, clip].map(\.fileURL)
        await server.refuseAttach(URLError(.notConnectedToInternet))
        try await phone.drain(to: server)

        let waiting = try await phone.queue.operationsForMediaRetention(
            ownerUserID: phone.owner, kind: .attachMemoryMedia
        )
        let named = try #require(waiting).flatMap(MemoryQueuedUploads.uploads(in:)).flatMap(\.fileURLs)
        #expect(Set(named.map(\.lastPathComponent)) == Set(files.map(\.lastPathComponent)))

        await server.refuseAttach(nil)
        try await phone.drain(.manualRefresh, to: server)
        #expect(await server.everAdded.count == 3)
        #expect(await server.attachedMotions.count == 1)
        #expect(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(try await phone.isIdle())
    }

    /// The person describes a photo they added, and both wait.
    @Test func aDescriptionOfAnAddedPhotoReachesIt() async throws {
        let memoryID = try await phone.saveMemory(photos: 1, of: visitID)
        #expect(await phone.addPhoto(to: memoryID))
        let base = try #require(phone.model.record(for: memoryID)?.snapshot)
        let photo = try #require(base.visibleMedia.last)
        _ = try await phone.service.updateMemory(
            ownerUserID: phone.owner, memoryID: memoryID, expectedRevision: base.revision, title: "Lake",
            memoryDate: base.memoryDate,
            photoDescriptions: [MemoryPhotoDescription(mediaAssetID: photo.mediaAssetID, text: "The pier")],
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 60)
        )

        for _ in 0 ..< 2 { try await phone.drain(.manualRefresh, to: server) }

        #expect(await server.photos.first { $0.linkID == photo.memoryMediaID }?.text == "The pier")
        #expect(try await phone.isIdle())
    }
}
