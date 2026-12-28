import Foundation
import SwiftData

extension SwiftDataMemoryRecordRepository {
    /// Gives every new memory that waits a fresh try, and fills the ones that `redactHistory` emptied before
    /// they were sent. Their words and photos are the person's own and still in the queue, which sends nothing
    /// of a memory that is empty here. Returns whether it filled one. Sending has to stand still meanwhile, and
    /// the caller clears `MemoryRecordCache` and the queue's cache after it saves.
    nonisolated static func prepareWaiting(owner: UUID, couple: UUID, in context: ModelContext) throws -> Bool {
        let emptied = try context.fetch(FetchDescriptor<LocalMemoryRecord>(predicate: #Predicate {
            $0.ownerUserID == owner && $0.coupleID == couple && $0.createdByUserID == owner && $0.title == nil
        })).filter(\.isUnavailable)
        let unfinished = try unfinishedWrites(owner: owner, in: context)
        guard !emptied.isEmpty || unfinished.contains(where: \.lacksReceipt) else { return false }
        let queue = Dictionary(grouping: unfinished) { write in
            write.requestData.flatMap(MemoryPendingOperationRefresh.memoryID(in:))
        }
        var hasFilled = false
        for (memoryID, writes) in queue {
            guard let memory = WaitingMemory(writes, owner: owner, couple: couple) else { continue }
            // A memory the person deleted while it waited must not reach the partner now.
            if !writes.contains(where: { $0.operationKind == .hideMemory }) {
                writes.filter(\.lacksReceipt).forEach { $0.forgetTries() }
            }
            guard let row = emptied.first(where: { $0.memoryID == memoryID }) else { continue }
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

/// A memory the server doesn't have yet, put together again from the writes that wait to send it.
private nonisolated struct WaitingMemory {
    private var title: String
    private var place: MemoryPlace?
    private var note: MemoryNoteSnapshot?
    private var media: [MemoryMediaSnapshot]
    private let owner: UUID

    /// Nil when the server already has the memory, or when its write can't be read and so can't be sent.
    init?(_ writes: [LocalPendingSyncOperation], owner: UUID, couple: UUID) {
        guard let create = writes.first(where: { $0.operationKind == .createMemory }),
              let memory = Self.read(CreateMemoryOperationPayload.self, from: create),
              memory.coupleID == couple else { return nil }
        self.owner = owner
        (title, place, media) = (memory.title, memory.place, memory.optimisticMedia)
        note = memory.noteBody.map { Self.note($0, revision: 1, owner: owner, at: create.localCreatedAt) }
        for write in writes { replay(write) }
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
    /// Whether the app stops the write at its next try, or has done so (`mustConfirmDelivery`). The server keeps
    /// receipts for 30 days, so the phone can't ask what came of an older try. A new memory needs no answer,
    /// because the server takes its ID and each of its photos only once. Trying again can't make a second one.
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
