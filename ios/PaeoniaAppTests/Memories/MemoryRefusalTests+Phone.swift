import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// The app's own store, view model, service and memory handlers, with a server in memory.
@MainActor
struct RefusalPhone {
    let owner = UUID()
    let couple = UUID()
    let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let uploads = RefusingUploads()
    let images = MemoryTestImageCache()
    let chat = ChatTestGateway(threadID: UUID(), messageID: UUID())
    let server: RefusingMemoryServer
    let queue: SwiftDataPendingSyncOperationRepository
    let records: SwiftDataMemoryRecordRepository
    let model: MemoriesViewModel

    init() async throws {
        let container = try PaeoniaLocalStore(inMemory: true).container
        server = RefusingMemoryServer(owner: owner, couple: couple)
        queue = SwiftDataPendingSyncOperationRepository(container: container)
        records = SwiftDataMemoryRecordRepository(container: container, mediaCache: nil)
        model = MemoriesViewModel(
            memoryService: MemoryDataService(memoryStore: records, pendingOperationStore: queue),
            operationProvider: MemoryTestOperationProvider(), mediaImageCache: images, imageProvider: nil,
            draftStore: makeIsolatedMemoryDraftStore()
        )
        await model.configure(currentUserID: owner, coupleID: couple)
    }

    func context(_ reason: SyncRequestReason = .localChange) -> SyncContext {
        SyncContext(session: SyncSession(userID: owner), reason: reason, pendingOperationStore: queue)
    }

    /// One run of the queue, and what the screen shows after it.
    func drain(_ reason: SyncRequestReason = .localChange) async throws {
        try await PendingSyncOperationDrainStream(
            handlers: [
                CreateMemoryPendingOperationHandler(gateway: server, memoryStore: records, uploader: uploads),
                UpdateMemoryPendingOperationHandler(gateway: server, memoryStore: records),
                SetMemoryPlacePendingOperationHandler(gateway: server, memoryStore: records),
                HideMemoryPendingOperationHandler(gateway: server, memoryStore: records),
                UpsertMemoryNotePendingOperationHandler(gateway: server, memoryStore: records),
                AttachMemoryMediaPendingOperationHandler(gateway: server, memoryStore: records, uploader: uploads),
                RemoveMemoryMediaPendingOperationHandler(gateway: server, memoryStore: records),
                CreateChatThreadOperationHandler(
                    gateway: chat, cache: FileThreadChatCache(directoryURL: folder)
                ),
            ],
            beginBackgroundTime: { {} }, reloadWidgets: { _ in }
        ).push(context: context(reason))
        await model.load()
    }

    /// Whether nothing is left to send or to decide about.
    func isIdle() async throws -> Bool {
        for kind in MemoryPendingOperationRefresh.memoryWriteKinds {
            let left = try await queue.operationsForMediaRetention(ownerUserID: owner, kind: kind)
            if left?.isEmpty == false { return false }
        }
        return true
    }

    func saveMemory(photo: Bool = false, video: PreparedVideo? = nil) async throws -> UUID {
        let memoryID = UUID()
        var media = photo ? MemoryDraftMedia.photos([makeMemoryTestImageData(color: .systemPink)]) : []
        if let video { media.append(MemoryDraftMedia(content: .video(video))) }
        try #require(await model.createMemory(
            memoryID: memoryID, title: "Lake", date: "2026-06-30", note: "Cold water", media: media
        ))
        return memoryID
    }

    func edit(_ memoryID: UUID, title: String, date: String, video: PreparedVideo? = nil) async -> Bool {
        guard let base = model.record(for: memoryID) else { return false }
        return await model.saveEdits(MemoryEdit(
            base: base, title: title, date: date, note: base.snapshot.ownNote?.visibleBody ?? "",
            newMedia: video.map { [MemoryDraftMedia(content: .video($0))] } ?? [], removedMedia: [],
            place: base.snapshot.place
        )).isSaved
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
    private var refusal: (any Error)?
    private(set) var memories: [UUID: MemoryRemoteRow] = [:]
    /// Every try, refused ones too.
    private(set) var creates: [Create] = []
    private(set) var updates: [UpdateMemoryOperationPayload] = []
    /// What the server took.
    private(set) var attaches: [AttachMemoryMediaOperationPayload] = []
    private(set) var hides = 0
    /// Every change to a memory that got through.
    private(set) var changes = 0

    init(owner: UUID, couple: UUID) {
        self.owner = owner
        self.couple = couple
    }

    func refuse(_ error: (any Error)?) { refusal = error }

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
    private func change(_ memoryID: UUID) throws {
        if let refusal { throw refusal }
        guard let memory = memories[memoryID] else {
            throw PaeoniaConvexError.server(code: "42501", message: "active entitled memory access is required")
        }
        keep(memoryID, title: memory.title)
        changes += 1
    }

    func loadMemory(id: UUID) -> MemoryRemoteRow? { memories[id] }

    func createMemory(_ payload: CreateMemoryOperationPayload, operation: SyncClientOperation) throws -> UUID {
        creates.append(Create(operationID: operation.id, payload: payload))
        if let refusal { throw refusal }
        keep(payload.memoryID, title: payload.title, media: payload.optimisticMedia.map(\.memoryMediaID))
        return payload.memoryID
    }

    func updateMemory(
        _ payload: UpdateMemoryOperationPayload, operation _: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        updates.append(payload)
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
        try change(payload.memoryID)
        attaches.append(payload)
        return payload.optimisticMedia.map(\.memoryMediaID)
    }

    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload, operation _: SyncClientOperation
    ) throws -> UUID {
        throw PaeoniaConvexError.server(code: "42501", message: "memory media is not writable")
    }
}

actor RefusingUploads {
    private var refusal: (any Error)?
    /// The description of every upload the server took, by its asset id.
    private(set) var texts: [UUID: String] = [:]

    func refuse(_ error: (any Error)?) { refusal = error }

    func uploadMedia(
        _ media: MemoryUploadMedia, memoryMediaID: UUID, coupleID _: UUID,
        reserveOperation _: SyncClientOperation, finalizeOperation _: SyncClientOperation
    ) throws -> MemoryMediaUploadResult {
        if let refusal { throw refusal }
        let id = media.mediaAssetID ?? UUID()
        texts[id] = media.accessibilityText ?? ""
        return MemoryMediaUploadResult(memoryMediaID: memoryMediaID, mediaAssetID: id)
    }
}

extension RefusingUploads: MemoryMediaUploading {}
