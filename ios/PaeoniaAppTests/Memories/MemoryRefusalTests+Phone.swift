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
    let evictions = EvictedMedia()
    let chat = ChatTestGateway(threadID: UUID(), messageID: UUID())
    let server: RefusingMemoryServer
    let queue: SwiftDataPendingSyncOperationRepository
    let records: SwiftDataMemoryRecordRepository
    let service: MemoryDataService
    let model: MemoriesViewModel
    let container: ModelContainer

    init() async throws {
        container = try PaeoniaLocalStore(inMemory: true).container
        let pair = EncryptionFixture.Pair()
        (owner, couple) = (pair.alice.id, pair.couple)
        encryption = PaeoniaEncryption(retries: ContentRetryStore(directory: folder.appending(path: "seals")))
        encryption.install(pair.session(for: pair.alice))
        uploads = RefusingUploads(encryption: encryption)
        server = RefusingMemoryServer(owner: owner, couple: couple, encryption: encryption)
        queue = SwiftDataPendingSyncOperationRepository(container: container)
        records = SwiftDataMemoryRecordRepository(container: container, mediaCache: evictions)
        service = MemoryDataService(
            memoryStore: records, pendingOperationStore: queue, encryption: encryption, imageCache: images
        )
        model = MemoriesViewModel(
            memoryService: service,
            operationProvider: MemoryTestOperationProvider(), mediaImageCache: images, imageProvider: nil,
            draftStore: makeIsolatedMemoryDraftStore()
        )
        await model.configure(currentUserID: owner, coupleID: couple)
    }

    func context(
        _ reason: SyncRequestReason = .localChange, through store: (any PendingSyncOperationPersisting)? = nil
    ) -> SyncContext {
        SyncContext(
            session: SyncSession(userID: owner, activeCoupleID: couple), reason: reason,
            pendingOperationStore: store ?? queue,
            encryption: encryption
        )
    }

    /// One run of the queue, and what the screen shows after it. `partners` has a memory the partner made.
    /// With `receipts` the run checks whose each write is, like the app does, and asks them about old writes.
    /// `transfers` sends the files that go through `media`.
    func drain(
        _ reason: SyncRequestReason = .localChange, through store: (any PendingSyncOperationPersisting)? = nil,
        to partners: VisitJoinServer? = nil, receipts: OperationReceiptLookup? = nil,
        media: (any MemoryMediaUploading)? = nil, transfers: UploadTransfers? = nil
    ) async throws {
        let server: any MemoryGateway = partners ?? self.server
        let uploads: any MemoryMediaUploading = media ?? partners ?? self.uploads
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
                CreateChatThreadOperationHandler(gateway: chat, cache: FileThreadChatCache(directoryURL: folder)),
                SendChatMessageOperationHandler(gateway: chat, cache: FileThreadChatCache(directoryURL: folder)),
                DeleteChatMessageOperationHandler(gateway: chat, cache: FileThreadChatCache(directoryURL: folder)),
            ],
            access: receipts == nil && transfers == nil
                ? nil : PendingSyncAccess { [encryption] in try encryption.requireIdentity() },
            receiptLookup: receipts, transfers: transfers, beginBackgroundTime: { {} }, reloadWidgets: { _ in }
        ).push(context: context(reason, through: store))
        await model.load()
    }

    /// A new key clears the memories on the phone, and the server fills them again. The queue is kept, so
    /// what waits in it is no longer in its memory.
    func loseHistory(of memoryID: UUID) async throws {
        let row = try #require(await server.loadMemory(id: memoryID))
        try await loseHistory(refilling: [row])
        #expect(model.record(for: memoryID)?.snapshot.media.isEmpty == true)
    }

    func loseHistory(refilling rows: [MemoryRemoteRow]) async throws {
        let context = ModelContext(container)
        try SwiftDataMemoryRecordRepository.redactHistory(owner: owner, couple: nil, in: context)
        try context.save()
        MemoryRecordCache.shared.invalidate(container: container, ownerUserID: owner)
        try await records.saveRemote(rows, ownerUserID: owner, mergePolicy: .preserveLocalChanges)
        await model.load()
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

    func saveMemory(
        photos: Int = 0, video: PreparedVideo? = nil, note: String = "Cold water", of visitID: UUID? = nil
    ) async throws -> UUID {
        let memoryID = UUID()
        var media = MemoryDraftMedia.photos(
            (0 ..< photos).map { _ in makeMemoryTestImageData(color: .systemPink) }
        )
        if let video { media.append(MemoryDraftMedia(content: .video(video))) }
        try #require(await model.createMemory(
            memoryID: memoryID, title: "Lake", date: "2026-06-30", note: note, media: media, visitID: visitID
        ))
        return memoryID
    }

    func addPhoto(to memoryID: UUID) async -> Bool {
        await add(MemoryDraftMedia.photos([makeMemoryTestImageData(color: .systemPink)]), to: memoryID)
    }

    func add(
        _ media: [MemoryDraftMedia], to memoryID: UUID, removing removed: [MemoryMediaSnapshot] = []
    ) async -> Bool {
        guard let base = model.record(for: memoryID) else { return false }
        return await model.saveEdits(MemoryEdit(
            base: base, title: base.snapshot.title ?? "", date: base.snapshot.memoryDate,
            note: base.snapshot.ownNote?.visibleBody ?? "", newMedia: media, removedMedia: removed, place: nil
        )).isSaved
    }

    func twoPhotos() -> [MemoryDraftMedia] {
        MemoryDraftMedia.photos([UIColor.systemPink, .systemTeal].map { makeMemoryTestImageData(color: $0) })
    }

    /// The removal alone, as when the app quits before the rest of the edit.
    func remove(_ photo: UUID, from memoryID: UUID) async throws {
        _ = try await service.removeMemoryMedia(
            ownerUserID: owner, memoryID: memoryID, memoryMediaID: photo,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 50)
        )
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
            base: base, title: base.snapshot.title ?? "", date: base.snapshot.memoryDate,
            note: base.snapshot.ownNote?.visibleBody ?? "", newMedia: [],
            removedMedia: Array(base.snapshot.visibleMedia.prefix(count)), place: nil
        ))
    }

    /// Only the start of it is a film, which is all that the app checks.
    func makeVideo(of size: Int = 16) throws -> PreparedVideo {
        let folder = MemoryDraftMedia.videoDirectoryURL()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("\(UUID().uuidString).mp4")
        let film = Data([0, 0, 0, 16]) + Data("ftypisom0000".utf8) + Data(count: size - 16)
        try film.write(to: file)
        return PreparedVideo(
            fileURL: file, width: 720, height: 1_280, durationMs: 4_000, byteSize: Int64(film.count)
        )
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

    /// A message that waits for the first one, which makes the chat.
    func addToChat(of memoryID: UUID, _ text: String = "And so clear") async throws {
        let payload = SendChatMessagePayload(
            subject: .memory(memoryID), coupleID: couple, threadID: nil, body: text
        )
        try await queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: SyncClientOperation(clientID: UUID(), clientSequence: 2),
            operationKind: .sendThreadMessage, idempotencyScope: "chat",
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
    private var losesAnswer = false
    private var isAway = false
    /// What the server took under each operation ID.
    private var taken: [UUID: Data] = [:]
    /// The memory that each new one's operation made.
    private var made: [UUID: UUID] = [:]
    /// Every photo a memory ever had, by its memory media id. The partner may have seen it.
    private(set) var everShown: Set<UUID> = []
    private(set) var memories: [UUID: MemoryRemoteRow] = [:]
    /// The photos of each memory, by their asset ids.
    private(set) var photos: [UUID: Set<UUID>] = [:]
    /// The asset id of every photo a memory ever had, by its memory media id.
    private var assetIDs: [UUID: UUID] = [:]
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

    /// Takes the next photos or new memory, and the phone never hears about it.
    func loseNextAnswer() { losesAnswer = true }

    /// The server keeps what it answered for 30 days.
    func forgetReceipts() { taken = [:] }

    /// Does the work of a request once. A repeat only gets the answer again, and the same operation with
    /// another request is refused.
    private func once(_ operation: SyncClientOperation, _ request: some Encodable, work: () throws -> Void) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(request)
        guard taken[operation.id, default: data] == data else {
            throw PaeoniaConvexError.server(code: "23505", message: "client operation replay hash mismatch")
        }
        if taken[operation.id] == nil { try work() }
        taken[operation.id] = data
        defer { losesAnswer = false }
        if losesAnswer { throw URLError(.networkConnectionLost) }
    }

    private func add(_ media: [MemoryMediaSnapshot], to memoryID: UUID) {
        photos[memoryID, default: []].formUnion(media.map(\.mediaAssetID))
        for photo in media { assetIDs[photo.memoryMediaID] = photo.mediaAssetID }
    }

    func partnerDeletes(_ memoryID: UUID) {
        keep(memoryID, title: memories[memoryID]?.title, deletedAt: Date())
        refusal = PaeoniaConvexError.server(code: "42501", message: "active entitled memory access is required")
    }

    private func keep(_ memoryID: UUID, title: String?, media: [UUID] = [], deletedAt: Date? = nil) {
        everShown.formUnion(media)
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

    /// The network is gone.
    func goAway() { isAway = true }
    func comeBack() { isAway = false }

    func loadMemory(id: UUID) throws -> MemoryRemoteRow? {
        if isAway { throw URLError(.notConnectedToInternet) }
        return memories[id]
    }

    func receipt(for operation: SyncClientOperation) -> OperationAcknowledgment {
        OperationAcknowledgment(committed: made[operation.id] != nil, memoryID: made[operation.id])
    }

    func useUp(_ create: SyncClientOperation) throws {
        if let refusal { throw refusal }
        guard made[create.id] == nil else { throw PaeoniaConvexError.operationTaken }
        taken[create.id] = Data()
    }

    func createMemory(_ payload: CreateMemoryOperationPayload, operation: SyncClientOperation) throws -> UUID {
        creates.append(Create(operationID: operation.id, payload: payload))
        _ = try encryption.sealText(payload.title, for: ContentBinding(
            "memory_title", object: payload.memoryID.encryptionID, revision: operation.id.encryptionID
        ))
        if let refusal { throw refusal }
        guard payload.noteBody != nil || !payload.mediaAssetIDs.isEmpty else {
            throw PaeoniaConvexError.server(code: "23514", message: "memory must include a note or media")
        }
        try once(operation, CreateMemoryRequest(payload: payload, operation: operation)) {
            guard memories[payload.memoryID] == nil else {
                throw PaeoniaConvexError.server(
                    code: "23505", message: #"duplicate key value violates unique constraint "memories_pkey""#
                )
            }
            add(payload.optimisticMedia, to: payload.memoryID)
            keep(payload.memoryID, title: payload.title, media: payload.optimisticMedia.map(\.memoryMediaID))
            made[operation.id] = payload.memoryID
        }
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
        keep(payload.memoryID, title: memories[payload.memoryID]?.title, deletedAt: Date())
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
        _ payload: AttachMemoryMediaOperationPayload, operation: SyncClientOperation
    ) throws -> [UUID] {
        if let photoRefusal { throw photoRefusal }
        if let refusal { throw refusal }
        try once(operation, AttachMemoryMediaRequest(payload: payload, operation: operation)) {
            try change(payload.memoryID, adding: payload.optimisticMedia.map(\.memoryMediaID))
            add(payload.optimisticMedia, to: payload.memoryID)
            attaches.append(payload)
        }
        return payload.optimisticMedia.map(\.memoryMediaID)
    }

    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload, operation _: SyncClientOperation
    ) throws -> UUID {
        if let refusal { throw refusal }
        guard let memory = memories.values.first(where: { $0.memoryMediaIDs.contains(payload.memoryMediaID) }) else {
            throw PaeoniaConvexError.server(code: "42501", message: "memory media is not removable")
        }
        keep(memory.memoryID, title: memory.title, media: memory.memoryMediaIDs.filter { $0 != payload.memoryMediaID })
        if let assetID = assetIDs[payload.memoryMediaID] { photos[memory.memoryID]?.remove(assetID) }
        return payload.memoryMediaID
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
    /// The uploads whose receipts are gone.
    private var forgotten: Set<UUID> = []
    private(set) var tries = 0
    /// The photo of every try, refused ones too, by its memory media id.
    private(set) var tried: [UUID] = []
    /// The description of every upload the server took, by its asset id.
    private(set) var texts: [UUID: String] = [:]

    init(encryption: PaeoniaEncryption) { self.encryption = encryption }

    /// `meanwhile` runs while a refused upload is on its way.
    func refuse(_ error: (any Error)?, meanwhile: (@Sendable () async -> Void)? = nil) {
        (refusal, self.meanwhile) = (error, meanwhile)
    }

    /// The server keeps what it answered for 30 days, and the photos for good.
    func forgetReceipts() { forgotten.formUnion(sealed.keys) }

    /// What the server does with uploads that nothing has used for a week.
    func deleteUnused() { deleted.formUnion(sealed.keys) }

    /// What the server does with the file of a removed photo.
    func delete(_ upload: MemoryQueuedUpload) { deleted.insert(upload.reserveOperation.id) }

    func uploadMedia(
        _ media: MemoryUploadMedia, memoryMediaID: UUID, coupleID _: UUID,
        reserveOperation: SyncClientOperation, finalizeOperation _: SyncClientOperation
    ) async throws -> MemoryMediaUploadResult {
        tries += 1
        tried.append(memoryMediaID)
        await meanwhile?()
        if let refusal { throw refusal }
        guard !forgotten.contains(reserveOperation.id) else {
            throw PaeoniaConvexError.server(
                code: "23505", message: #"duplicate key value violates unique constraint "media_assets_id_unique_idx""#
            )
        }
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

/// What left the caches for photos and videos.
actor EvictedMedia {
    private(set) var assetIDs: Set<UUID> = []

    func evict(mediaAssetIDs: [UUID]) { assetIDs.formUnion(mediaAssetIDs) }
}

extension EvictedMedia: MediaCacheEvicting {}
