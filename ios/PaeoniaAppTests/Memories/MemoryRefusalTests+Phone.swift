import Foundation
import SwiftData
import Testing
import UIKit
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// The app's own store, view model, service and memory handlers, with a server in memory.
@MainActor
struct RefusalPhone {
    let owner: UUID
    let couple: UUID
    let encryption: PaeoniaEncryption
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let uploads: RefusingUploads
    let images = MemoryTestImageCache()
    let chat = ChatTestGateway(threadID: UUID(), messageID: UUID())
    let server: RefusingMemoryServer
    let queue: SwiftDataPendingSyncOperationRepository
    let records: SwiftDataMemoryRecordRepository
    let model: MemoriesViewModel
    private let container: ModelContainer

    init() async throws {
        container = try PaeoniaLocalStore(inMemory: true).container
        let pair = EncryptionFixture.Pair()
        (owner, couple) = (pair.alice.id, pair.couple)
        encryption = PaeoniaEncryption(retries: ContentRetryStore(directory: folder.appending(path: "seals")))
        encryption.install(pair.session(for: pair.alice))
        uploads = RefusingUploads(encryption: encryption)
        server = RefusingMemoryServer(owner: owner, couple: couple, encryption: encryption)
        queue = SwiftDataPendingSyncOperationRepository(container: container)
        records = SwiftDataMemoryRecordRepository(container: container, mediaCache: nil)
        model = MemoriesViewModel(
            memoryService: MemoryDataService(
                memoryStore: records, pendingOperationStore: queue, encryption: encryption, imageCache: images
            ),
            operationProvider: MemoryTestOperationProvider(), mediaImageCache: images, imageProvider: nil,
            draftStore: makeIsolatedMemoryDraftStore()
        )
        await model.configure(currentUserID: owner, coupleID: couple)
    }

    func context(_ reason: SyncRequestReason = .localChange) -> SyncContext {
        SyncContext(
            session: SyncSession(userID: owner), reason: reason, pendingOperationStore: queue, encryption: encryption
        )
    }

    /// One run of the queue, and what the screen shows after it.
    func drain(_ reason: SyncRequestReason = .localChange) async throws {
        try await PendingSyncOperationDrainStream(
            handlers: [
                CreateMemoryPendingOperationHandler(
                    gateway: server, memoryStore: records, uploader: uploads, imageCache: images,
                    encryption: encryption
                ),
                UpdateMemoryPendingOperationHandler(gateway: server, memoryStore: records),
                SetMemoryPlacePendingOperationHandler(gateway: server, memoryStore: records),
                HideMemoryPendingOperationHandler(gateway: server, memoryStore: records),
                UpsertMemoryNotePendingOperationHandler(gateway: server, memoryStore: records),
                AttachMemoryMediaPendingOperationHandler(
                    gateway: server, memoryStore: records, uploader: uploads, imageCache: images,
                    encryption: encryption
                ),
                RemoveMemoryMediaPendingOperationHandler(gateway: server, memoryStore: records),
                CreateChatThreadOperationHandler(
                    gateway: chat, cache: FileThreadChatCache(directoryURL: folder)
                ),
            ],
            beginBackgroundTime: { {} }, reloadWidgets: { _ in }
        ).push(context: context(reason))
        await model.load()
    }

    /// A new key clears the memories on the phone, and the server fills them again. The queue is kept, so
    /// what waits in it is no longer in its memory.
    func loseHistory(of memoryID: UUID) async throws {
        let context = ModelContext(container)
        try SwiftDataMemoryRecordRepository.redactHistory(owner: owner, couple: nil, in: context)
        try context.save()
        MemoryRecordCache.shared.invalidate(container: container, ownerUserID: owner)
        let row = try #require(await server.loadMemory(id: memoryID))
        try await records.saveRemote([row], ownerUserID: owner, mergePolicy: .preserveLocalChanges)
        await model.load()
        #expect(model.record(for: memoryID)?.snapshot.media.isEmpty == true)
    }

    /// The sealed copies that the next try of a write would repeat.
    var sealedCopies: [URL] {
        let mine = folder.appending(path: "seals").appending(path: owner.encryptionID)
        return (try? FileManager.default.contentsOfDirectory(at: mine, includingPropertiesForKeys: nil)) ?? []
    }

    /// Whether nothing is left to send or to decide about.
    func isIdle() async throws -> Bool {
        for kind in MemoryPendingOperationRefresh.memoryWriteKinds {
            let left = try await queue.operationsForMediaRetention(ownerUserID: owner, kind: kind)
            if left?.isEmpty == false { return false }
        }
        return true
    }

    func saveMemory(photos: Int = 0, video: PreparedVideo? = nil) async throws -> UUID {
        let memoryID = UUID()
        var media = MemoryDraftMedia.photos(
            (0 ..< photos).map { _ in makeMemoryTestImageData(color: .systemPink) }
        )
        if let video { media.append(MemoryDraftMedia(content: .video(video))) }
        try #require(await model.createMemory(
            memoryID: memoryID, title: "Lake", date: "2026-06-30", note: "Cold water", media: media
        ))
        return memoryID
    }

    func addPhoto(to memoryID: UUID) async -> Bool {
        guard let base = model.record(for: memoryID) else { return false }
        return await model.saveEdits(MemoryEdit(
            base: base, title: base.snapshot.title ?? "", date: base.snapshot.memoryDate, note: "Cold water",
            newMedia: MemoryDraftMedia.photos([makeMemoryTestImageData(color: .systemPink)]), removedMedia: [],
            place: nil
        )).isSaved
    }

    func edit(_ memoryID: UUID, title: String, date: String, video: PreparedVideo? = nil) async -> Bool {
        guard let base = model.record(for: memoryID) else { return false }
        return await model.saveEdits(MemoryEdit(
            base: base, title: title, date: date, note: base.snapshot.ownNote?.visibleBody ?? "",
            newMedia: video.map { [MemoryDraftMedia(content: .video($0))] } ?? [], removedMedia: [],
            place: base.snapshot.place
        )).isSaved
    }

    func removePhotos(from memoryID: UUID, count: Int) async {
        guard let base = model.record(for: memoryID) else { return }
        _ = await model.saveEdits(MemoryEdit(
            base: base, title: base.snapshot.title ?? "", date: base.snapshot.memoryDate, note: "Cold water",
            newMedia: [], removedMedia: Array(base.snapshot.visibleMedia.prefix(count)), place: nil
        ))
    }

    func makeVideo() throws -> PreparedVideo {
        let folder = MemoryDraftMedia.videoDirectoryURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(UUID().uuidString).mp4")
        try Data([7, 7]).write(to: file)
        return PreparedVideo(fileURL: file, width: 720, height: 1_280, durationMs: 4_000, byteSize: 2)
    }

    /// The first comment on a memory, which also starts its chat.
    func comment(on memoryID: UUID) async throws {
        let payload = CreateChatThreadPayload(subject: .memory(memoryID), coupleID: couple, body: "So cold")
        try await queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: SyncClientOperation(clientID: UUID(), clientSequence: 1),
            operationKind: .createChatThreadWithMessage, idempotencyScope: "chat",
            requestData: JSONEncoder().encode(payload)
        ))
    }
}

/// Keeps the memories the phone sends, and throws `refusal` at every write while it is set.
actor RefusingMemoryServer: MemoryGateway {
    struct Create: Equatable {
        let operationID: UUID
        let payload: CreateMemoryOperationPayload
    }

    private let owner: UUID
    private let couple: UUID
    private let encryption: PaeoniaEncryption
    private var refusal: (any Error)?
    private var photoRefusal: (any Error)?
    private var losesPhotoAnswer = false
    private(set) var memories: [UUID: MemoryRemoteRow] = [:]
    /// The photos of each memory, by their asset ids.
    private(set) var photos: [UUID: Set<UUID>] = [:]
    /// Every try, refused ones too.
    private(set) var creates: [Create] = []
    private(set) var updates: [UpdateMemoryOperationPayload] = []
    /// What the server took.
    private(set) var attaches: [AttachMemoryMediaOperationPayload] = []
    private(set) var hides = 0
    /// Every change to a memory that got through.
    private(set) var changes = 0

    init(owner: UUID, couple: UUID, encryption: PaeoniaEncryption) {
        self.owner = owner
        self.couple = couple
        self.encryption = encryption
    }

    func refuse(_ error: (any Error)?) { refusal = error }

    func refuseMorePhotos(_ error: (any Error)?) { photoRefusal = error }

    /// Adds the next photos, and the phone never hears about it.
    func loseNextPhotoAnswer() { losesPhotoAnswer = true }

    func partnerDeletes(_ memoryID: UUID) {
        keep(memoryID, title: memories[memoryID]?.title, deletedAt: Date())
        refusal = PaeoniaConvexError.server(code: "42501", message: "active entitled memory access is required")
    }

    private func keep(_ memoryID: UUID, title: String?, media: [UUID] = [], deletedAt: Date? = nil) {
        memories[memoryID] = .fixture(
            ownerUserID: owner, memoryID: memoryID, coupleID: couple, title: title,
            revision: (memories[memoryID]?.revision ?? 0) + 1, deletedAt: deletedAt, memoryMediaIDs: media,
            syncUpdatedAt: Date()
        )
    }

    /// Like the server, which has no memory to change before it took the create.
    private func change(_ memoryID: UUID, adding: [UUID] = []) throws {
        if let refusal { throw refusal }
        guard let memory = memories[memoryID] else {
            throw PaeoniaConvexError.server(code: "42501", message: "active entitled memory access is required")
        }
        keep(memoryID, title: memory.title, media: memory.memoryMediaIDs + adding)
        changes += 1
    }

    func loadMemory(id: UUID) -> MemoryRemoteRow? { memories[id] }

    func createMemory(_ payload: CreateMemoryOperationPayload, operation: SyncClientOperation) throws -> UUID {
        creates.append(Create(operationID: operation.id, payload: payload))
        _ = try encryption.sealText(payload.title, for: ContentBinding(
            "memory_title", object: payload.memoryID.encryptionID, revision: operation.id.encryptionID
        ))
        if let refusal { throw refusal }
        photos[payload.memoryID] = Set(payload.mediaAssetIDs)
        keep(payload.memoryID, title: payload.title, media: payload.optimisticMedia.map(\.memoryMediaID))
        return payload.memoryID
    }

    func updateMemory(
        _ payload: UpdateMemoryOperationPayload, operation _: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        updates.append(payload)
        if let refusal { throw refusal }
        guard photos[payload.memoryID, default: []].isSuperset(of: payload.photoDescriptions.map(\.mediaAssetID)) else {
            throw PaeoniaConvexError.server(code: "42501", message: "photo description is not writable")
        }
        try change(payload.memoryID)
        return nil
    }

    func setMemoryPlace(
        _ payload: SetMemoryPlaceOperationPayload, operation _: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        try change(payload.memoryID)
        return nil
    }

    func hideMemory(
        _ payload: HideMemoryOperationPayload, operation _: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        hides += 1
        try change(payload.memoryID)
        return nil
    }

    func upsertMemoryNote(
        _ payload: UpsertMemoryNoteOperationPayload, operation _: SyncClientOperation
    ) throws -> MemoryNoteRevisionResponse? {
        try change(payload.memoryID)
        return nil
    }

    func deleteMemoryNote(_ payload: DeleteMemoryNoteOperationPayload, operation _: SyncClientOperation) throws {
        try change(payload.memoryID)
    }

    func attachMemoryMedia(
        _ payload: AttachMemoryMediaOperationPayload, operation _: SyncClientOperation
    ) throws -> [UUID] {
        if let photoRefusal { throw photoRefusal }
        try change(payload.memoryID, adding: payload.optimisticMedia.map(\.memoryMediaID))
        photos[payload.memoryID, default: []].formUnion(payload.mediaAssetIDs)
        attaches.append(payload)
        if losesPhotoAnswer {
            losesPhotoAnswer = false
            throw URLError(.networkConnectionLost)
        }
        return payload.optimisticMedia.map(\.memoryMediaID)
    }

    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload, operation _: SyncClientOperation
    ) throws -> UUID {
        throw PaeoniaConvexError.server(code: "42501", message: "memory media is not writable")
    }
}

/// Remembers the sealed bytes of every upload, like the server. The same operation with other bytes is
/// refused, because each seal is new unless the phone repeats the one it kept.
actor RefusingUploads {
    private let encryption: PaeoniaEncryption
    private var refusal: (any Error)?
    private var meanwhile: (@Sendable () async -> Void)?
    private var sealed: [UUID: String] = [:]
    private var deleted: Set<UUID> = []
    private(set) var tries = 0
    /// The description of every upload the server took, by its asset id.
    private(set) var texts: [UUID: String] = [:]

    init(encryption: PaeoniaEncryption) { self.encryption = encryption }

    /// `meanwhile` runs while a refused upload is on its way.
    func refuse(_ error: (any Error)?, meanwhile: (@Sendable () async -> Void)? = nil) {
        (refusal, self.meanwhile) = (error, meanwhile)
    }

    /// What the server does with uploads that nothing has used for a week.
    func deleteUnused() { deleted.formUnion(sealed.keys) }

    func uploadMedia(
        _ media: MemoryUploadMedia, memoryMediaID: UUID, coupleID _: UUID,
        reserveOperation: SyncClientOperation, finalizeOperation _: SyncClientOperation
    ) async throws -> MemoryMediaUploadResult {
        tries += 1
        await meanwhile?()
        if let refusal { throw refusal }
        let id = media.mediaAssetID ?? UUID()
        let intent = try encryption.sealText("1", for: ContentBinding(
            "media_reserve_memory_photo", object: id.encryptionID, revision: reserveOperation.id.encryptionID
        ))
        guard sealed[reserveOperation.id, default: intent] == intent else {
            throw PaeoniaConvexError.server(code: "23505", message: "client operation replay hash mismatch")
        }
        guard !deleted.contains(reserveOperation.id) else { throw MemoryRefusalTests.uploadGone }
        sealed[reserveOperation.id] = intent
        texts[id] = media.accessibilityText ?? ""
        return MemoryMediaUploadResult(memoryMediaID: memoryMediaID, mediaAssetID: id)
    }
}

extension RefusingUploads: MemoryMediaUploading {}
