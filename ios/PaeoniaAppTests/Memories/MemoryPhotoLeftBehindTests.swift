import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// Up to 1.1, a photo added to a memory that then joined the partner's stayed behind. The write with the
/// picture gave up, and the one for the joined memory had no picture, so the server refused it. The first
/// one stays on the phone for a week, and after the update the photo goes from there.
@MainActor
struct MemoryPhotoLeftBehindTests {
    private let phone: RefusalPhone
    private let server: VisitJoinServer
    private let partner = UUID()
    private let visitID = UUID()
    private let joinedID = UUID()

    init() async throws {
        phone = try await RefusalPhone()
        server = VisitJoinServer(
            me: phone.owner, partner: partner, coupleID: phone.couple, joinedID: joinedID, visitID: visitID,
            uploads: phone.uploads
        )
        await server.useEncryptedJoin()
        await server.seedPartner(photo: UUID())
    }

    /// Where the write for the joined memory stood when the person updated.
    enum Second: CaseIterable {
        case refused, waiting, triedOffline
        /// The write has been over for more than a month, and nobody has opened the app since.
        case refusedLongAgo
    }

    private struct Left {
        let waitingID: UUID
        let photos: [MemoryMediaSnapshot]
        let old: PendingSyncOperationSnapshot
        /// The writes for the joined memory, one for each photo.
        let second: [SyncClientOperation]
    }

    /// The rows of 1.0 to 1.1 after the join, and the joined memory, which shows the photos on this phone.
    private func leaveBehind(_ media: [MemoryDraftMedia]? = nil, _ state: Second = .refused) async throws -> Left {
        let waitingID = try await phone.saveMemory(photos: 1, of: visitID)
        #expect(await phone.add(media ?? phone.twoPhotos(), to: waitingID))
        let photos = try #require(phone.model.record(for: waitingID)?.snapshot.visibleMedia.dropFirst())
        let create = try #require(try await writes(.createMemory).first)
        let old = try #require(try await writes(.attachMemoryMedia).first)
        try await phone.queue.discard([old.operation.id])
        try await phone.drain(to: server)
        #expect(await server.everAdded.count == 1)

        let joinedAt = Date(timeIntervalSinceNow: state == .refusedLongAgo ? -40 * 86_400 : 0)
        try await leave(old, at: joinedAt)
        var second: [SyncClientOperation] = []
        for photo in photos {
            let key = "attach:\(photo.memoryMediaID)"
            let operation = SyncClientOperation(
                id: VisitMemoryJoin.stableOperation(key, after: create.operation, order: 0).id,
                clientID: create.operation.clientID, clientSequence: create.operation.clientSequence,
                localCreatedAt: joinedAt.addingTimeInterval(Double(second.count))
            )
            _ = try await phone.service.attachMemoryMedia(
                ownerUserID: phone.owner, memoryID: joinedID, optimisticMedia: [photo], operation: operation
            )
            if state != .waiting { try await phone.queue.markSending(clientOperationID: operation.id, at: joinedAt) }
            switch state {
            case .waiting:
                break
            case .triedOffline:
                try await phone.queue.markRetryableFailure(
                    clientOperationID: operation.id, failure: PendingSyncFailure(URLError(.timedOut)),
                    nextRetryAt: nil, at: joinedAt
                )
            case .refused, .refusedLongAgo:
                try await end(operation, at: joinedAt, "Memory change refused: 23514 asset is not usable")
            }
            second.append(operation)
        }
        await phone.model.load()
        #expect(phone.model.record(for: joinedID)?.snapshot.visibleMemoryMediaIDs.count == 2 + photos.count)
        return Left(waitingID: waitingID, photos: Array(photos), old: old, second: second)
    }

    /// Queues a write that was on the waiting memory, and ends it the way the join did.
    private func leave(_ write: PendingSyncOperationSnapshot, at date: Date = Date()) async throws {
        try await phone.queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: phone.owner, operation: write.operation,
            operationKind: try #require(write.operationKind), idempotencyScope: write.idempotencyScope,
            requestData: write.requestData
        ))
        try await end(write.operation, at: date)
    }

    private func end(
        _ operation: SyncClientOperation, at date: Date = Date(),
        _ reason: String = "The memory joined the partner's memory for the visit"
    ) async throws {
        try await phone.queue.markTerminalFailure(
            clientOperationID: operation.id, errorDescription: reason, at: date
        )
    }

    private func writes(_ kind: SyncPendingOperationKind) async throws -> [PendingSyncOperationSnapshot] {
        try await phone.queue.inFlightOperations(ownerUserID: phone.owner, kind: kind)
    }

    private func update(drains: Int = 3) async throws {
        for _ in 0 ..< drains { try await phone.drain(.manualRefresh, to: server) }
    }

    /// The photos that reached the partner, in a fixed order, so one that came twice shows.
    private var arrived: [String] {
        get async { await server.everAdded.dropFirst().map(\.uuidString).sorted() }
    }

    private func sorted(_ photos: some Sequence<MemoryMediaSnapshot>) -> [String] {
        photos.map(\.memoryMediaID.uuidString).sorted()
    }

    @Test(arguments: Second.allCases)
    func photosLeftBehindReachTheJoinedMemoryAfterAnUpdate(second: Second) async throws {
        let left = try await leaveBehind(nil, second)

        try await update()

        #expect(await arrived == sorted(left.photos))
        #expect(phone.model.record(for: joinedID)?.snapshot.visibleMemoryMediaIDs.count == 4)
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(try await phone.isIdle())
    }

    /// The app stops an old write that was tried until the server confirms it. The server refused these, so it
    /// never could.
    @Test func aPhotoLeftBehindLongAgoCountsAsNeverTried() async throws {
        let left = try await leaveBehind(nil, .refusedLongAgo)

        try await MemoryPendingOperationRefresh.sendPhotosLeftBehind(
            phone.owner, memoryStore: phone.records, pendingStore: phone.queue
        )

        let waiting = try await writes(.attachMemoryMedia)
        #expect(waiting.map(\.operation.id) == left.second.map(\.id))
        let session = SyncSession(userID: phone.owner)
        #expect(waiting.allSatisfy { $0.operation.outsideReceiptWindow && !$0.mustConfirmDelivery(in: session) })
    }

    enum Trouble: CaseIterable { case answerLost, refused, offlineForLong }

    /// The picture is with the write that sends it from the first run on, so the old one may go.
    @Test(arguments: Trouble.allCases)
    func aPhotoLeftBehindSurvivesTroubleOnTheWay(trouble: Trouble) async throws {
        let left = try await leaveBehind()

        switch trouble {
        case .answerLost: await server.loseNextAttachAnswer()
        case .refused: await server.refuseAttach(MemoryRefusalTests.tooMany)
        case .offlineForLong: await server.refuseAttach(URLError(.notConnectedToInternet))
        }
        try await update(drains: 2)
        if trouble == .refused { #expect(phone.model.notSentMemoryIDs == [joinedID]) }
        try await phone.queue.discard([left.old.operation.id])
        await server.refuseAttach(nil)
        await phone.model.sendAgain(joinedID)
        try await update()

        #expect(await arrived == sorted(left.photos))
        #expect(try await phone.isIdle())
    }

    /// Nothing is deleted before the pictures have moved, also when the phone is full or the app quits.
    @Test func aPhotoLeftBehindLongAgoSurvivesAFullPhone() async throws {
        let left = try await leaveBehind(nil, .refusedLongAgo)
        let full = HookedPendingStore(phone.queue, isFull: true) {}

        try await phone.drain(through: full, to: server)
        #expect(await arrived.isEmpty)
        try await update()

        #expect(await arrived == sorted(left.photos))
        #expect(try await phone.isIdle())
    }

    enum Removal: CaseIterable {
        /// From the joined memory, with the removal still waiting or already done, or by deleting that memory.
        case waiting, done, withTheJoinedMemory
        /// Before the update, from the memory that waited, whose join had to run twice.
        case beforeTheJoin, beforeTheJoinEnded, withTheWaitingMemory
        /// After the update, before the photo has gone.
        case onItsWay
    }

    @Test(arguments: Removal.allCases)
    func aPhotoThePersonRemovedStaysAway(removal: Removal) async throws {
        let left = try await leaveBehind()
        let removed = left.photos[0]

        switch removal {
        case .waiting:
            try await phone.remove(removed.memoryMediaID, from: joinedID)
        case .done:
            let row = try #require(await server.loadMemory(id: joinedID))
            try await phone.records.saveRemote(
                [row], ownerUserID: phone.owner, mergePolicy: .overwriteLocalChanges
            )
        case .withTheJoinedMemory:
            await phone.model.deleteMemory(try #require(phone.model.record(for: joinedID)))
        case .beforeTheJoin:
            try await phone.queue.discard([left.second[0].id])
            _ = try await phone.service.attachMemoryMedia(
                ownerUserID: phone.owner, memoryID: joinedID, optimisticMedia: [removed], operation: left.second[0]
            )
            try await end(left.second[0])
        case .beforeTheJoinEnded:
            try await leaveOnTheWaitingMemory(.removeMemoryMedia, RemoveMemoryMediaOperationPayload(
                memoryID: left.waitingID, memoryMediaID: removed.memoryMediaID
            ))
        case .withTheWaitingMemory:
            try await leaveOnTheWaitingMemory(.hideMemory, HideMemoryOperationPayload(
                memoryID: left.waitingID, expectedRevision: 1
            ))
        case .onItsWay:
            await server.refuseAttach(URLError(.notConnectedToInternet))
            try await update(drains: 1)
            try await phone.remove(removed.memoryMediaID, from: joinedID)
            await server.refuseAttach(nil)
        }
        try await update()

        // The server's copy, and a deleted memory, take the other photo with them.
        let takesBoth = [.done, .withTheJoinedMemory, .withTheWaitingMemory].contains(removal)
        #expect(await arrived == (takesBoth ? [] : sorted(left.photos.dropFirst())))
        if removal != .onItsWay { #expect(await !phone.uploads.tried.contains(removed.memoryMediaID)) }
        #expect(try await phone.isIdle())
    }

    private func leaveOnTheWaitingMemory(_ kind: SyncPendingOperationKind, _ payload: some Encodable) async throws {
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 70)
        try await phone.queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: phone.owner, operation: operation, operationKind: kind, idempotencyScope: "memory",
            requestData: JSONEncoder().encode(payload)
        ))
        try await end(operation)
    }

    /// A photo that went up before the join got there, and its second write is done.
    @Test func aPhotoThatIsThereAlreadyIsNotSentAgain() async throws {
        let left = try await leaveBehind()
        try await phone.queue.discard([left.second[0].id])

        try await update()

        #expect(await arrived == sorted(left.photos.dropFirst()))
        #expect(await !phone.uploads.tried.contains(left.photos[0].memoryMediaID))
        #expect(try await phone.isIdle())
    }

    /// The old versions deleted a video's file at their next launch. A Live Photo then goes without its clip.
    @Test(arguments: [true, false])
    func aVideoLeftBehindGoesWhileItsFileIsThere(hasFiles: Bool) async throws {
        let (video, clip) = (try phone.makeVideo(), try phone.makeVideo())
        let files = [video, clip].map(\.fileURL)
        let livePhoto = MemoryDraftMedia.Content.livePhoto(makeMemoryTestImageData(color: .systemPink), motion: clip)
        let left = try await leaveBehind([.init(content: .video(video)), .init(content: livePhoto)])
        if !hasFiles { for file in files { try FileManager.default.removeItem(at: file) } }

        try await update()

        #expect(await arrived == sorted(hasFiles ? left.photos : left.photos.filter { $0.kind == .image }))
        #expect(await server.attachedMotions.count == (hasFiles ? 1 : 0))
        #expect(files.allSatisfy { !FileManager.default.fileExists(atPath: $0.path) })
        #expect(phone.model.notSentMemoryIDs.isEmpty)
        #expect(try await phone.isIdle())
    }

    /// The cleanup after a launch can run before the queue does.
    @Test func theLaunchCleanupKeepsAVideoLeftBehind() async throws {
        let video = try phone.makeVideo()
        _ = try await leaveBehind([.init(content: .video(video))])
        let folder = phone.folder.appending(path: "videos")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for name in [video.fileURL.lastPathComponent, "unused.mp4"] {
            try Data([7]).write(to: folder.appending(path: name))
        }

        await OutgoingMediaSweep.sweep(
            OutgoingMediaSweep.Files(
                chat: phone.folder.appending(path: "chat"), memories: folder,
                temporary: phone.folder.appending(path: "work"),
                uploads: EncryptedMediaUploadStore(directory: phone.folder.appending(path: "sealed")),
                encryption: phone.encryption, processStart: .distantFuture
            ),
            ownerUserID: phone.owner, token: LocalPrivacyWriteGuard.shared.token(ownerUserID: phone.owner),
            pending: phone.queue
        ) { .init() }

        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(left == [video.fileURL.lastPathComponent])
    }
}
