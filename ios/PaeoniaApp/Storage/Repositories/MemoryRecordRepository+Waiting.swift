import Foundation
import SwiftData

extension SwiftDataMemoryRecordRepository {
    /// Notes in every waiting write which of its photos the person removed, as a removal does by itself now.
    /// Earlier builds left that to the queued removal and the memory on the phone, and both can forget it. The
    /// person can take a removal that stopped out of the queue, and a lost key empties the memory. So this has
    /// to run before anything is emptied. Sending has to stand still, and the caller clears the queue's cache.
    nonisolated static func rememberRemovedPhotos(owner: UUID, couple: UUID, in context: ModelContext) throws {
        let writes = try unfinishedWrites(owner: owner, in: context)
        let sending = writes.filter { $0.operationKind == .createMemory || $0.operationKind == .attachMemoryMedia }
        guard !sending.isEmpty else { return }
        let decoder = JSONDecoder()
        var removed: [UUID: Date] = [:]
        for write in writes where write.operationKind == .removeMemoryMedia {
            guard let removal = write.requestData.flatMap({
                try? decoder.decode(RemoveMemoryMediaOperationPayload.self, from: $0)
            }) else { continue }
            removed[removal.memoryMediaID] = write.localCreatedAt
        }
        let memoryIDs = sending.compactMap { $0.requestData.flatMap(MemoryPendingOperationRefresh.memoryID(in:)) }
        for row in try context.fetch(FetchDescriptor<LocalMemoryRecord>(predicate: #Predicate {
            $0.ownerUserID == owner && $0.coupleID == couple && memoryIDs.contains($0.memoryID)
        })) {
            for photo in (try? decoder.decode([MemoryMediaSnapshot].self, from: row.mediaData)) ?? [] {
                if let date = photo.deletedAt { removed[photo.memoryMediaID] = date }
            }
        }
        guard !removed.isEmpty else { return }
        for write in sending { try write.remember(removed) }
    }

    /// Gives every new memory and added photo that waits a fresh try, and fills the new memories that
    /// `redactHistory` emptied before they were sent. Their words and photos are the person's own and still in
    /// the queue, which sends nothing of a memory that is empty here. Returns whether it filled one. Sending has
    /// to stand still meanwhile, and the caller clears `MemoryRecordCache` and the queue's cache after it saves.
    nonisolated static func prepareWaiting(owner: UUID, couple: UUID, in context: ModelContext) throws -> Bool {
        let emptied = try context.fetch(FetchDescriptor<LocalMemoryRecord>(predicate: #Predicate {
            $0.ownerUserID == owner && $0.coupleID == couple && $0.createdByUserID == owner && $0.title == nil
        })).filter(\.isUnavailable)
        let unfinished = try unfinishedWrites(owner: owner, in: context)
        guard !emptied.isEmpty || unfinished.contains(where: \.lacksReceipt) else { return false }
        let queue = Dictionary(grouping: unfinished) { write in
            write.requestData.flatMap(MemoryPendingOperationRefresh.memoryID(in:))
        }
        let memoryIDs = queue.keys.compactMap(\.self)
        let rows = try context.fetch(FetchDescriptor<LocalMemoryRecord>(predicate: #Predicate {
            $0.ownerUserID == owner && $0.coupleID == couple && memoryIDs.contains($0.memoryID)
        }))
        var hasFilled = false
        for (memoryID, writes) in queue {
            guard let memory = WaitingMemory(writes, owner: owner, couple: couple) else { continue }
            let row = rows.first { $0.memoryID == memoryID }
            // One memory that can't be read must not hold back the others.
            if memory.isNew || row != nil, (try? memory.isDeleted(writes, in: row)) == false {
                writes.filter { $0.lacksReceipt && (memory.isNew || $0.operationKind == .attachMemoryMedia) }
                    .forEach { $0.forgetTries() }
            }
            guard memory.isNew, let row = emptied.first(where: { $0.memoryID == memoryID }) else { continue }
            try memory.fill(row)
            hasFilled = true
        }
        return hasFilled
    }

    /// Oldest first.
    private nonisolated static func unfinishedWrites(
        owner: UUID, in context: ModelContext
    ) throws -> [LocalPendingSyncOperation] {
        let kinds = MemoryPendingOperationRefresh.memoryWriteKinds.map(\.rawValue)
        let (sent, gaveUp) = (
            SyncPendingOperationStatus.succeeded.rawValue, SyncPendingOperationStatus.failedTerminal.rawValue
        )
        return try context.fetch(FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate {
                $0.ownerUserID == owner && kinds.contains($0.operationKindRawValue)
                    && $0.statusRawValue != sent && $0.statusRawValue != gaveUp
            },
            sortBy: [SortDescriptor(\.localCreatedAt), SortDescriptor(\.clientSequence)]
        ))
    }
}

/// What the writes that wait make of a memory. That is all of it when the server doesn't have it yet, and
/// otherwise only what they change.
private nonisolated struct WaitingMemory {
    /// Whether the server doesn't have the memory yet.
    let isNew: Bool
    private var title = ""
    private var place: MemoryPlace?
    private var note: MemoryNoteSnapshot?
    private var media: [MemoryMediaSnapshot] = []
    private let owner: UUID

    /// Nil when the write of a new memory can't be read and so can't be sent.
    init?(_ writes: [LocalPendingSyncOperation], owner: UUID, couple: UUID) {
        self.owner = owner
        let create = writes.first { $0.operationKind == .createMemory }
        isNew = create != nil
        if let create {
            guard let memory = Self.read(CreateMemoryOperationPayload.self, from: create),
                  memory.coupleID == couple else { return nil }
            (title, place, media) = (memory.title, memory.place, memory.optimisticMedia)
            note = memory.noteBody.map { Self.note($0, revision: 1, owner: owner, at: create.localCreatedAt) }
        }
        for write in writes { replay(write) }
    }

    /// Whether the person deleted the memory, or something the writes would still send, so none of it may
    /// reach the partner now. They can take a deletion that stopped out of the queue in the encryption
    /// settings, and then only the memory on the phone knows of it.
    func isDeleted(_ writes: [LocalPendingSyncOperation], in row: LocalMemoryRecord?) throws -> Bool {
        if writes.contains(where: { $0.operationKind == .hideMemory }) { return true }
        guard let row else { return false }
        let decoder = JSONDecoder()
        let gone = Set(try decoder.decode([MemoryMediaSnapshot].self, from: row.mediaData)
            .filter { $0.deletedAt != nil }.map(\.memoryMediaID))
        let ownNote = try row.ownNoteData.map { try decoder.decode(MemoryNoteSnapshot.self, from: $0) }
        return row.deletedAt != nil
            || media.contains { $0.isVisible && gone.contains($0.memoryMediaID) }
            || (isNew && note?.visibleBody != nil && ownNote?.deletedAt != nil)
    }

    /// Does to the memory what `MemoryDataService` did to it when the person made the change.
    private mutating func replay(_ write: LocalPendingSyncOperation) {
        let (owner, date) = (owner, write.localCreatedAt)
        switch write.operationKind {
        case .updateMemory:
            take(write) { (memory, edit: UpdateMemoryOperationPayload) in
                memory.title = edit.title
                memory.media = memory.media.map { $0.applying(edit.photoDescriptions, author: owner) }
            }
        case .setMemoryPlace:
            take(write) { (memory, change: SetMemoryPlaceOperationPayload) in
                if change.onlyIfAbsent != true || memory.place == nil { memory.place = change.place }
            }
        case .upsertMemoryNote:
            take(write) { (memory, change: UpsertMemoryNoteOperationPayload) in
                let revision = (change.expectedRevision ?? 0) + 1
                memory.note = Self.note(change.body, revision: revision, owner: owner, at: date)
            }
        case .deleteMemoryNote:
            take(write) { (memory, change: DeleteMemoryNoteOperationPayload) in
                memory.note = Self.note(nil, revision: change.expectedRevision, owner: owner, at: date)
            }
        case .attachMemoryMedia:
            take(write) { (memory, add: AttachMemoryMediaOperationPayload) in
                memory.media = (memory.media + add.optimisticMedia).uniquedByMemoryMediaID().sortedForMemoryDisplay()
            }
        case .removeMemoryMedia:
            take(write) { (memory, removal: RemoveMemoryMediaOperationPayload) in
                memory.media = memory.media.map {
                    $0.memoryMediaID == removal.memoryMediaID ? $0.removed(at: date) : $0
                }
            }
        default:
            return
        }
    }

    /// Passes over a change that can't be read, which can't be sent either.
    private mutating func take<Payload: Decodable>(
        _ write: LocalPendingSyncOperation, _ change: (inout Self, Payload) -> Void
    ) {
        guard let payload = Self.read(Payload.self, from: write) else { return }
        change(&self, payload)
    }

    /// Only what `redactHistory` empties. The rest of the row was never gone.
    func fill(_ row: LocalMemoryRecord) throws {
        let encoder = JSONEncoder()
        let visible = media.filter(\.isVisible)
        row.visibleMemoryMediaIDsData = try encoder.encode(visible.map(\.memoryMediaID))
        row.visibleMediaAssetIDsData = try encoder.encode(visible.map(\.mediaAssetID))
        row.mediaData = try encoder.encode(media)
        row.ownNoteData = try note.map(encoder.encode)
        row.placeData = try place.map(encoder.encode)
        row.title = title
    }

    private static func read<Payload: Decodable>(_: Payload.Type, from write: LocalPendingSyncOperation) -> Payload? {
        write.requestData.flatMap { try? JSONDecoder().decode(Payload.self, from: $0) }
    }

    private static func note(_ body: String?, revision: Int, owner: UUID, at date: Date) -> MemoryNoteSnapshot {
        MemoryNoteSnapshot(
            noteID: nil, userID: owner, body: body, revision: revision, updatedAt: date,
            deletedAt: body == nil ? date : nil, moderationStatus: .visible
        )
    }
}

private extension LocalPendingSyncOperation {
    nonisolated func remember(_ removed: [UUID: Date]) throws {
        if operationKind == .createMemory {
            try remember(removed, in: CreateMemoryOperationPayload.self)
        } else {
            try remember(removed, in: AttachMemoryMediaOperationPayload.self)
        }
    }

    /// Nobody can send a write that can't be read.
    private nonisolated func remember<Payload: MemoryPhotosPayload>(
        _ removed: [UUID: Date], in _: Payload.Type
    ) throws {
        guard let payload = requestData.flatMap({ try? JSONDecoder().decode(Payload.self, from: $0) }) else { return }
        let next = removed.reduce(payload) { $0.remembering(removalOf: $1.key, at: $1.value) }
        if next != payload { requestData = try JSONEncoder().encode(next) }
    }

    /// Whether the app stops the write at its next try, or has done so (`mustConfirmDelivery`). The server keeps
    /// receipts for 30 days, so the phone can't ask what came of an older try. A new memory or an added photo
    /// needs no answer, because the server takes each ID only once. Trying again can't make a second one.
    nonisolated var lacksReceipt: Bool {
        guard operationEnvelope.outsideReceiptWindow, !operationEnvelope.isFutureDated, status != .refused
        else { return false }
        return status != .queued || attemptCount > 0
    }

    nonisolated func forgetTries() {
        status = .queued
        attemptCount = 0
        timedOutAttempts = 0
        nextRetryAt = nil
        lastError = nil
        lastFailureKindRawValue = nil
    }
}
