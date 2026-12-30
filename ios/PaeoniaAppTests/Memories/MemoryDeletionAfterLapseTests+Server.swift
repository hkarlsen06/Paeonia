import Foundation
@testable import PaeoniaApp

/// Answers like `memories.ts`. It keeps a receipt for 30 days, and looks for a photo by its own ID, in whichever
/// memory has it.
actor MemoryKeepingServer: MemoryGateway {
    struct Note: Equatable {
        let id = UUID()
        var body: String
        var revision = 1
        var updatedAt = Date()
    }

    struct Memory: Equatable {
        let id: UUID
        let author: UUID
        var title: String
        var visitID: UUID?
        var callID: UUID?
        var revision = 1
        var isDeleted = false
        var note: Note?
        /// The asset of each photo, by its memory media ID.
        var photos: [UUID: UUID] = [:]
        var changedAt = Date()
    }

    private let owner: UUID
    private let couple: UUID
    private(set) var memories: [UUID: Memory] = [:]
    /// Every photo a memory ever had. The partner may have seen it.
    private(set) var everShown: Set<UUID> = []
    /// Every request that takes something away, also a refused one.
    private(set) var deletions = 0
    /// Every request.
    private(set) var requests = 0
    /// Every new memory that left the phone, whatever became of it.
    private(set) var creates = 0
    private var receipts: [UUID: UUID] = [:]
    /// The operation IDs of new memories that the phone took back.
    private var usedUp: Set<UUID> = []
    private var losesCreates = false
    private var useUpFailure: (any Error)?
    private var hideFailure: (any Error)?
    private var duringUpload: (@Sendable () async -> Void)?
    /// New memories that the phone gave up on and the network still has.
    private var onTheirWay: [@Sendable (isolated MemoryKeepingServer) throws -> Void] = []
    private var daysPassed = 0
    private var failure: (any Error)?
    private var losesAnswers = false
    private var isPaid = true
    private var takesNotes = true
    private var crashesAtNextPhoto = false
    /// The assets whose file it had and deleted.
    private var cleared: Set<UUID> = []

    init(owner: UUID, couple: UUID) { (self.owner, self.couple) = (owner, couple) }

    func fail(_ error: (any Error)?) { failure = error }
    func loseAnswers(_ loses: Bool) { losesAnswers = loses }

    /// The files arrive. The phone hears nothing about the memory, and it gets here with `deliverLateCreates`.
    func loseCreates(_ loses: Bool) { losesCreates = loses }

    /// Runs while the next file is on its way.
    func duringNextUpload(_ action: @escaping @Sendable () async -> Void) { duringUpload = action }

    func failUseUp(_ error: (any Error)?) { useUpFailure = error }

    func failHide(_ error: (any Error)?) { hideFailure = error }

    func dropLateCreates() { onTheirWay = [] }

    func deliverLateCreates() {
        let late = onTheirWay
        onTheirWay = []
        for create in late { try? create(self) }
    }

    func pay(_ pays: Bool) { isPaid = pays }
    func takeNotes(_ takes: Bool) { takesNotes = takes }
    /// Convex answers without a code when a function fails by itself.
    func crashAtNextPhoto() { crashesAtNextPhoto = true }

    /// What it does with the file of a removed photo, and with files that nothing has used for a week.
    func clear(_ assets: [UUID]) { cleared.formUnion(assets) }

    func pass(days: Int) {
        let time = Double(days) * 86_400
        for id in memories.keys { memories[id]?.note?.updatedAt.addTimeInterval(-time) }
        daysPassed += days
        if daysPassed >= 30 { (receipts, usedUp) = ([:], []) }
    }

    /// The partner made a memory of the same visit first.
    func addPartnersMemory(_ id: UUID = UUID(), of visitID: UUID? = nil, photo: UUID) -> UUID {
        let memory = Memory(id: id, author: UUID(), title: "Trip", visitID: visitID, photos: [photo: photo])
        memories[memory.id] = memory
        return memory.id
    }

    /// From another device, the partner's or the person's own.
    func change(_ memoryID: UUID, _ change: @Sendable (inout Memory) -> Void) {
        guard var memory = memories[memoryID] else { return }
        change(&memory)
        memory.changedAt = Date()
        memories[memoryID] = memory
    }

    func receipt(for operation: SyncClientOperation) throws -> OperationAcknowledgment {
        requests += 1
        if let failure { throw failure }
        guard !operation.outsideReceiptWindow else {
            throw PaeoniaConvexError.server(
                code: PaeoniaConvexError.accessDeniedCode, message: "operation receipt unavailable"
            )
        }
        return OperationAcknowledgment(committed: receipts[operation.id] != nil, memoryID: receipts[operation.id])
    }

    private func once(_ operation: SyncClientOperation, _ work: () throws -> UUID) throws -> UUID {
        requests += 1
        if let failure { throw failure }
        guard !usedUp.contains(operation.id) else { throw PaeoniaConvexError.operationTaken }
        if let answer = receipts[operation.id] { return answer }
        let answer = try work()
        receipts[operation.id] = answer
        if losesAnswers { throw URLError(.networkConnectionLost) }
        return answer
    }

    private static func refusal(_ message: String, code: String = "42501") -> PaeoniaConvexError {
        .server(code: code, message: message)
    }

    private func writable(_ memoryID: UUID) throws -> Memory {
        guard let memory = memories[memoryID], !memory.isDeleted, isPaid else {
            throw Self.refusal("active entitled memory access is required")
        }
        return memory
    }

    private func save(_ memory: Memory) -> UUID {
        everShown.formUnion(memory.photos.keys)
        change(memory.id) { $0 = memory }
        return memory.id
    }

    func useUp(_ create: SyncClientOperation) throws {
        requests += 1
        if let failure = failure ?? useUpFailure { throw failure }
        guard receipts[create.id] == nil else { throw PaeoniaConvexError.operationTaken }
        usedUp.insert(create.id)
        if losesAnswers { throw URLError(.networkConnectionLost) }
    }

    func createMemory(_ payload: CreateMemoryOperationPayload, operation: SyncClientOperation) throws -> UUID {
        creates += 1
        if losesCreates {
            onTheirWay.append { server in _ = try server.make(payload, operation) }
            throw URLError(.networkConnectionLost)
        }
        return try make(payload, operation)
    }

    private func make(_ payload: CreateMemoryOperationPayload, _ operation: SyncClientOperation) throws -> UUID {
        try once(operation) {
            guard isPaid else { throw Self.refusal("active entitled couple access is required") }
            let photos = Dictionary(uniqueKeysWithValues: payload.optimisticMedia.map {
                ($0.memoryMediaID, $0.mediaAssetID)
            })
            guard memories[payload.memoryID] == nil, everShown.isDisjoint(with: photos.keys) else {
                throw Self.refusal("duplicate key value violates unique constraint", code: "23505")
            }
            if let source = payload.visitID ?? payload.callID,
               var joined = memories.values.first(where: {
                   [$0.visitID, $0.callID].contains(source) && !$0.isDeleted
               }) {
                joined.photos.merge(photos) { $1 }
                return save(joined)
            }
            let memory = Memory(
                id: payload.memoryID, author: owner, title: payload.title, visitID: payload.visitID,
                callID: payload.callID, note: payload.noteBody.map { Note(body: $0) }, photos: photos
            )
            memories[memory.id] = memory
            return save(memory)
        }
    }

    func updateMemory(
        _ payload: UpdateMemoryOperationPayload, operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        _ = try once(operation) {
            var memory = try writable(payload.memoryID)
            guard memory.revision == payload.expectedRevision else {
                throw Self.refusal("memory revision conflict", code: "40001")
            }
            (memory.title, memory.revision) = (payload.title, memory.revision + 1)
            return save(memory)
        }
        return nil
    }

    func setMemoryPlace(
        _ payload: SetMemoryPlaceOperationPayload, operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        _ = try once(operation) { save(try writable(payload.memoryID)) }
        return nil
    }

    func hideMemory(
        _ payload: HideMemoryOperationPayload, operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        deletions += 1
        if let hideFailure { throw hideFailure }
        _ = try once(operation) {
            var memory = try writable(payload.memoryID)
            guard memory.revision == payload.expectedRevision else {
                throw Self.refusal("memory revision conflict", code: "40001")
            }
            (memory.isDeleted, memory.revision) = (true, memory.revision + 1)
            return save(memory)
        }
        return nil
    }

    func upsertMemoryNote(
        _ payload: UpsertMemoryNoteOperationPayload, operation: SyncClientOperation
    ) throws -> MemoryNoteRevisionResponse? {
        guard takesNotes else { throw URLError(.networkConnectionLost) }
        _ = try once(operation) {
            var memory = try writable(payload.memoryID)
            guard payload.expectedRevision ?? 0 == memory.note?.revision ?? 0 else {
                throw Self.refusal("memory note revision conflict", code: "40001")
            }
            var note = memory.note ?? Note(body: payload.body, revision: 0)
            (note.body, note.revision, note.updatedAt) = (payload.body, note.revision + 1, Date())
            memory.note = note
            return save(memory)
        }
        return nil
    }

    func deleteMemoryNote(_ payload: DeleteMemoryNoteOperationPayload, operation: SyncClientOperation) throws {
        deletions += 1
        _ = try once(operation) {
            var memory = try writable(payload.memoryID)
            guard let note = memory.note else { return memory.id }
            guard note.revision == payload.expectedRevision else {
                throw Self.refusal("memory note revision conflict", code: "40001")
            }
            memory.note = nil
            return save(memory)
        }
    }

    func attachMemoryMedia(
        _ payload: AttachMemoryMediaOperationPayload, operation: SyncClientOperation
    ) throws -> [UUID] {
        _ = try once(operation) {
            var memory = try writable(payload.memoryID)
            for photo in payload.optimisticMedia { memory.photos[photo.memoryMediaID] = photo.mediaAssetID }
            return save(memory)
        }
        return payload.optimisticMedia.map(\.memoryMediaID)
    }

    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload, operation: SyncClientOperation
    ) throws -> UUID {
        deletions += 1
        if crashesAtNextPhoto {
            crashesAtNextPhoto = false
            throw PaeoniaConvexError.server(code: nil, message: "Server Error")
        }
        return try once(operation) {
            guard let having = memories.values.first(where: { $0.photos[payload.memoryMediaID] != nil }) else {
                throw Self.refusal("memory media is not removable")
            }
            var memory = try writable(having.id)
            memory.photos[payload.memoryMediaID] = nil
            return save(memory)
        }
    }

    func loadMemory(id: UUID) throws -> MemoryRemoteRow? {
        requests += 1
        if let failure { throw failure }
        guard isPaid else { throw Self.refusal("active entitled couple access is required") }
        return memories[id].map(row)
    }

    /// What the live feed sends again when the subscription is back.
    var rows: [MemoryRemoteRow] { memories.values.map(row) }

    private func row(_ memory: Memory) -> MemoryRemoteRow {
        let (photos, note) = (memory.isDeleted ? [:] : memory.photos, memory.isDeleted ? nil : memory.note)
        let ids = photos.keys.sorted { $0.uuidString < $1.uuidString }
        return MemoryRemoteRow(
            memoryID: memory.id, coupleID: couple, title: memory.isDeleted ? nil : memory.title,
            memoryDate: "2026-06-30", place: nil, createdByUserID: memory.author, lastEditedByUserID: memory.author,
            revision: memory.revision, moderationStatus: .visible,
            deletedAt: memory.isDeleted ? memory.changedAt : nil,
            createdAt: Date(timeIntervalSince1970: 50), updatedAt: memory.changedAt, syncUpdatedAt: memory.changedAt,
            ownNoteID: note?.id, ownNoteBody: note?.body, ownNoteRevision: note?.revision,
            ownNoteUpdatedAt: note?.updatedAt, ownNoteDeletedAt: nil,
            ownNoteModerationStatus: note.map { _ in .visible },
            partnerNoteID: nil, partnerNoteUserID: nil, partnerNoteBody: nil, partnerNoteRevision: nil,
            partnerNoteUpdatedAt: nil, partnerNoteDeletedAt: nil, partnerNoteModerationStatus: nil,
            memoryMediaIDs: ids, mediaAssetIDs: ids.compactMap { photos[$0] },
            memoryMediaStates: ids.enumerated().compactMap { index, id in
                photos[id].map { asset in
                    MemoryMediaStateRow(
                        memoryMediaID: id, mediaAssetID: asset, ownerUserID: owner, sortOrder: index + 1,
                        deletedAt: nil, moderationStatus: .visible, assetDeletedAt: nil,
                        assetModerationStatus: .visible, assetStorageDeleteStatus: "none", mediaType: .image,
                        durationMs: nil, motionAssetID: nil, accessibilityText: nil, updatedAt: memory.changedAt
                    )
                }
            },
            threadID: nil, visitID: memory.visitID
        )
    }
}

extension MemoryKeepingServer: MemoryMediaUploading {
    func uploadMedia(
        _ media: MemoryUploadMedia, memoryMediaID: UUID, coupleID _: UUID,
        reserveOperation: SyncClientOperation, finalizeOperation _: SyncClientOperation
    ) async throws -> MemoryMediaUploadResult {
        requests += 1
        let action = duringUpload
        duringUpload = nil
        await action?()
        if let failure { throw failure }
        guard isPaid else { throw Self.refusal("active entitled couple access is required") }
        let asset = media.mediaAssetID ?? reserveOperation.id
        guard !cleared.contains(asset) else { throw MemoryRefusalTests.uploadGone }
        return MemoryMediaUploadResult(memoryMediaID: memoryMediaID, mediaAssetID: asset)
    }
}
