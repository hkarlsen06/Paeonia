import CryptoKit
import Foundation

/// Why the server put a memory saved on this phone into another one. Only a visit's memory and a
/// call's memory join, and only a visit's has a visit, so the memory says which it was.
nonisolated enum MemoryJoinKind: Equatable, Sendable {
    /// The partner's memory of the same visit. Both named it, so the person's title moves into
    /// their note.
    case visit
    /// The memory of an earlier call that this call came back to. The call memory's title is the
    /// app's, so only the photos and anything the person wrote move, after their note from before.
    case call

    init(visitID: UUID?) {
        self = visitID == nil ? .call : .visit
    }
}

nonisolated struct VisitMemoryJoin: Sendable {
    enum Write: Sendable {
        case note(String, expectedRevision: Int)
        case separate
        case place(MemoryPlace)
        case deleteNote(expectedRevision: Int)
        case remove(UUID)
        /// A queued add, for the joined memory now. It takes the place of the one with this operation ID.
        case attach(AttachMemoryMediaOperationPayload, replacing: UUID)
        case describe([MemoryPhotoDescription])
    }

    /// Photos and videos the person added to the waiting memory. Only this write has their pictures.
    struct QueuedAdd: Sendable {
        let operationID: UUID
        let payload: AttachMemoryMediaOperationPayload
    }

    /// The operation ID reaches the service. Base it on which edits contributed,
    /// never a digest of a note, photo description or place.
    let writes: [(key: String, write: Write)]
    private(set) var writing: CreateMemoryOperationPayload?

    /// `localJoinedNote` is the person's note on the joined memory as this phone has it, which
    /// holds a change of theirs that has not reached the server yet.
    init(
        waitingCopy waiting: MemorySnapshot,
        sentCreate sent: CreateMemoryOperationPayload,
        joinedRow joined: MemoryRemoteRow,
        localJoinedNote: String? = nil,
        descriptionEdits descriptions: [MemoryPhotoDescription],
        adds: [QueuedAdd] = [],
        sourceRevision: UUID
    ) {
        let owner = waiting.ownerUserID
        let kind = MemoryJoinKind(visitID: sent.visitID)
        let sentIDs = Set(sent.optimisticMedia.map(\.memoryMediaID))
        let ownOnJoined = joined.memoryMediaStates.map(\.snapshot).filter { $0.ownerUserID == owner && $0.isVisible }
        let initialNote = Self.note(title: sent.title, body: sent.noteBody, joinedTitle: joined.title)
        let cameWithJoin = kind == .visit && joined.ownNoteBodyRevision == nil &&
            initialNote != nil && initialNote == joined.ownNoteBody
        guard waiting.deletedAt == nil else {
            let theirs = sentIDs.union(waiting.media.filter { $0.ownerUserID == owner }.map(\.memoryMediaID))
            let theirPhotos = ownOnJoined.filter { theirs.contains($0.memoryMediaID) }
            writes = Self.undoingJoin(joined: joined, theirPhotos: theirPhotos, removesNote: cameWithJoin)
            return
        }

        var writes: [(key: String, write: Write)] = []
        let version = "\(sourceRevision)/\(joined.memoryID)/\(joined.revision)"
        // A call's note goes after the person's newest note there, so the join's write, which is
        // queued after their own change, never sends an older note over it.
        let joinedNote = kind == .call ? localJoinedNote ?? joined.ownNoteBody : joined.ownNoteBody
        let note = Self.note(
            kind: kind, title: waiting.title, body: waiting.ownNote?.visibleBody,
            joined: joinedNote, joinedTitle: joined.title
        )
        if let note, note != joinedNote {
            let revision = joined.ownNoteRevision ?? 0
            let concurrentNote = kind == .visit && !cameWithJoin &&
                (joined.ownNoteRevision != nil || (localJoinedNote != nil && localJoinedNote != note))
            writing = Self.contribution(waiting, sent, version: sourceRevision.uuidString, note: note)
            if concurrentNote || note.unicodeScalars.count > MemoryDataService.noteCharacterLimit {
                writes.append(("separate:\(sourceRevision)", .separate))
            } else {
                writes.append(("note:\(version)/\(revision)", .note(note, expectedRevision: revision)))
            }
        }
        if kind == .visit, joined.place == nil, let place = waiting.place {
            writes.append(("place:\(version)", .place(place)))
        }
        // A description needs its photo there first.
        self.writes = writes
            + Self.moves(of: adds, from: waiting, to: joined.memoryID, having: ownOnJoined, callID: sent.callID)
            + Self.mediaWrites(waiting, sent, ownOnJoined: ownOnJoined, descriptions: descriptions, version: version)
    }

    /// The adds that still wait, without a photo the person removed or one the joined memory has. An add
    /// moves once, because the write that replaces it takes its place in line in the same save.
    private static func moves(
        of adds: [QueuedAdd], from waiting: MemorySnapshot, to joinedID: UUID,
        having ownOnJoined: [MemoryMediaSnapshot], callID: UUID?
    ) -> [(key: String, write: Write)] {
        let left = Set(waiting.media.filter { !$0.isVisible }.map(\.memoryMediaID))
            .union(ownOnJoined.map(\.memoryMediaID))
        return adds.compactMap { add in
            let queued = add.payload.without(left)
            guard !queued.optimisticMedia.isEmpty else { return nil }
            let moved = AttachMemoryMediaOperationPayload(
                memoryID: joinedID, mediaAssetIDs: queued.mediaAssetIDs, optimisticMedia: queued.optimisticMedia,
                callID: callID, uploads: queued.uploads
            )
            return ("attach:\(add.operationID)", .attach(moved, replacing: add.operationID))
        }
    }

    private static func mediaWrites(
        _ waiting: MemorySnapshot, _ sent: CreateMemoryOperationPayload, ownOnJoined: [MemoryMediaSnapshot],
        descriptions: [MemoryPhotoDescription], version: String
    ) -> [(key: String, write: Write)] {
        var writes: [(key: String, write: Write)] = []
        let owner = waiting.ownerUserID
        let sentIDs = Set(sent.optimisticMedia.map(\.memoryMediaID))
        // An earlier try, whose answer was lost, can have added a photo the memory was sent without later.
        let known = sentIDs.union(waiting.media.map(\.memoryMediaID))
        let kept = waiting.media.filter { $0.ownerUserID == owner && $0.isVisible }
        let keptIDs = Set(kept.map(\.memoryMediaID))
        writes += ownOnJoined.filter { known.subtracting(keptIDs).contains($0.memoryMediaID) }
            .map { ("remove:\($0.memoryMediaID)", .remove($0.memoryMediaID)) }
        let changed = Self.edits(descriptions, on: kept)
        if !changed.isEmpty {
            writes.append(("describe:\(version)", .describe(changed)))
        }
        return writes
    }

    /// The photos already belong to the joined memory. Preserve only the waiting person's
    /// writing if the combined note no longer fits or another phone saved a note first.
    private static func contribution(
        _ waiting: MemorySnapshot, _ sent: CreateMemoryOperationPayload, version: String, note: String
    ) -> CreateMemoryOperationPayload {
        CreateMemoryOperationPayload(
            memoryID: UUID(hashing: "writing/\(waiting.memoryID)/\(version)"),
            coupleID: sent.coupleID, title: waiting.title ?? sent.title, memoryDate: waiting.memoryDate,
            noteBody: waiting.ownNote?.visibleBody ?? note, mediaAssetIDs: [], optimisticMedia: [],
            place: waiting.place, visitID: sent.visitID, joinedFrom: waiting.memoryID
        )
    }

    private static func edits(_ descriptions: [MemoryPhotoDescription], on kept: [MemoryMediaSnapshot])
        -> [MemoryPhotoDescription] {
        let keptAssets = Set(kept.map(\.mediaAssetID))
        let latest = Dictionary(descriptions.map { ($0.mediaAssetID, $0) }, uniquingKeysWith: { $1 })
        return latest.values.filter { keptAssets.contains($0.mediaAssetID) }
            .sorted { $0.mediaAssetID.uuidString < $1.mediaAssetID.uuidString }
    }

    /// Deleting the waiting copy only undoes the contribution made by the original join.
    /// An encrypted join moves photos and never adds a note on the server.
    private static func undoingJoin(
        joined: MemoryRemoteRow,
        theirPhotos: [MemoryMediaSnapshot],
        removesNote: Bool
    ) -> [(key: String, write: Write)] {
        var writes: [(key: String, write: Write)] = []
        if removesNote, joined.ownNoteBody != nil, let revision = joined.ownNoteRevision {
            writes.append(("delete-note:\(revision)", .deleteNote(expectedRevision: revision)))
        }
        return writes + theirPhotos.map { ("remove:\($0.memoryMediaID)", .remove($0.memoryMediaID)) }
    }

    func operationIDs(after create: SyncClientOperation) -> Set<UUID> {
        Set(writes.map { Self.stableOperation($0.key, after: create, order: 0).id })
    }

    /// The person's note on the joined memory. A visit's keeps their title on its first line. A
    /// call's keeps their note from before the join first, and a note that is already in it once.
    static func note(kind: MemoryJoinKind, title: String?, body: String?, joined: String?, joinedTitle: String?)
        -> String? {
        switch kind {
        case .visit:
            return note(title: title, body: body, joinedTitle: joinedTitle)
        case .call:
            guard let added = note(title: nil, body: body, joinedTitle: nil) else { return nil }
            guard let joined = joined?.trimmingCharacters(in: .whitespacesAndNewlines), !joined.isEmpty else {
                return added
            }
            return joined.contains(added) ? joined : "\(joined)\n\n\(added)"
        }
    }

    static func note(title: String?, body: String?, joinedTitle: String?) -> String? {
        let parts = [title == joinedTitle ? nil : title, body]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return parts.isEmpty ? nil : parts.joined(separator: "\n\n")
    }

    static func stableOperation(_ key: String, after create: SyncClientOperation, order: Int) -> SyncClientOperation {
        SyncClientOperation(
            id: UUID(hashing: "\(create.id.uuidString)/\(key)"),
            clientID: create.clientID,
            clientSequence: create.clientSequence,
            localCreatedAt: Date().addingTimeInterval(Double(order) / 1_000)
        )
    }
}

nonisolated extension UUID {
    /// The same id for the same text.
    init(hashing text: String) {
        let bytes = Array(SHA256.hash(data: Data(text.utf8)).prefix(16))
        self.init(uuid: (
            bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
            bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]
        ))
    }
}

extension MemoryDataService {
    /// Takes the person's own note off a memory. The memory and the partner's note stay.
    func deleteOwnNote(ownerUserID: UUID, memoryID: UUID, operation: SyncClientOperation) async throws
        -> MemoryRecord {
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        let existing = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
        guard let note = existing.snapshot.ownNote, note.visibleBody != nil, let revision = note.revision else {
            return existing
        }
        let write = VisitMemoryJoin.Write.deleteNote(expectedRevision: revision)
        let next = try await enqueue(write, on: existing, operation: operation)
        let refused = try await refusedChanges([.upsertMemoryNote], on: memoryID, ownerUserID: ownerUserID)
        try await MemoryPendingOperationRefresh.discard(refused, in: pendingOperationStore, encryption: encryption)
        try await cacheQueuedRecord(next)
        return next
    }

    func queue(
        _ plan: VisitMemoryJoin,
        on joinedID: UUID,
        ownerUserID: UUID,
        after create: SyncClientOperation
    ) async throws {
        guard var record = try await memoryStore.load(ownerUserID: ownerUserID, memoryID: joinedID) else { return }
        for (order, entry) in plan.writes.enumerated() {
            let operation = VisitMemoryJoin.stableOperation(entry.key, after: create, order: order)
            record = try await enqueue(entry.write, on: record, operation: operation, writing: plan.writing)
        }
        try await memoryStore.saveLocal(record)
    }

    /// Queues the write and returns the memory as it looks with it.
    private func enqueue(
        _ write: VisitMemoryJoin.Write,
        on record: MemoryRecord,
        operation: SyncClientOperation,
        writing: CreateMemoryOperationPayload? = nil
    ) async throws -> MemoryRecord {
        let (memory, next) = (record.snapshot, applying(write, to: record, operation: operation))
        let memoryID = memory.memoryID
        let scope = memoryID.uuidString.lowercased()
        func queue(_ kind: SyncPendingOperationKind, _ scope: String, _ payload: some Encodable) async throws {
            try await enqueue(
                ownerUserID: memory.ownerUserID, operation: operation, kind: kind, scope: scope, payload: payload
            )
        }
        switch write {
        case let .note(body, revision):
            try await queue(.upsertMemoryNote, "memory-note:\(scope)",
                UpsertMemoryNoteOperationPayload(
                    memoryID: memoryID, expectedRevision: revision, body: body, joinedWriting: writing
                ))
        case .separate:
            guard let writing else { throw ContentProtectionError.malformed }
            try await queueCreation(writing, ownerUserID: memory.ownerUserID, operation: operation)
        case let .place(place):
            let payload = SetMemoryPlaceOperationPayload(memoryID: memoryID, place: place, onlyIfAbsent: true)
            try await queue(.setMemoryPlace, "memory-place:\(scope)", payload)
        case let .deleteNote(revision):
            try await queue(
                .deleteMemoryNote, "memory-note:\(scope)",
                DeleteMemoryNoteOperationPayload(memoryID: memoryID, expectedRevision: revision)
            )
        case let .remove(mediaID):
            try await queue(
                .removeMemoryMedia, "memory-media:\(mediaID.uuidString.lowercased())",
                RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: mediaID)
            )
        case let .attach(payload, replaced):
            try await move(payload, inPlaceOf: replaced, showing: next, operation: operation)
        case let .describe(descriptions):
            try await queue(.updateMemory, "memory:\(scope)", UpdateMemoryOperationPayload(
                memoryID: memoryID, expectedRevision: memory.revision, title: memory.title ?? "",
                memoryDate: memory.memoryDate, baseTitle: memory.title, baseMemoryDate: memory.memoryDate,
                photoDescriptions: descriptions
            ))
        }
        return next
    }

    /// One save, so the photos are in line once, always with their pictures, and the memory shows them.
    private func move(
        _ add: AttachMemoryMediaOperationPayload, inPlaceOf replaced: UUID, showing memory: MemoryRecord,
        operation: SyncClientOperation
    ) async throws {
        var request = try request(
            ownerUserID: memory.snapshot.ownerUserID, operation: operation, kind: .attachMemoryMedia,
            scope: "memory-media:\(add.memoryID.uuidString.lowercased())", payload: add
        )
        request.replacing = [replaced]
        try await memoryStore.saveLocal(memory, sending: [request], in: pendingOperationStore)
    }

    private func applying(
        _ write: VisitMemoryJoin.Write,
        to record: MemoryRecord,
        operation: SyncClientOperation
    ) -> MemoryRecord {
        let snapshot = record.snapshot
        let at = operation.localCreatedAt
        let note = { (body: String?, revision: Int) in
            MemoryNoteSnapshot(
                noteID: snapshot.ownNote?.noteID, userID: snapshot.ownerUserID, body: body, revision: revision,
                updatedAt: at, deletedAt: body == nil ? at : nil, moderationStatus: .visible
            )
        }
        switch write {
        case .separate:
            return record
        case let .note(body, revision):
            return self.record(
                from: record, operation: operation, syncStatus: .dirty, ownNote: note(body, revision + 1)
            )
        case let .place(place):
            return self.record(from: record, operation: operation, syncStatus: .dirty, place: place)
        case let .deleteNote(revision):
            return self.record(from: record, operation: operation, syncStatus: .dirty, ownNote: note(nil, revision))
        case let .remove(mediaID):
            let media = snapshot.media.map { $0.memoryMediaID == mediaID ? $0.removed(at: at) : $0 }
            return self.record(record, media: media, operation)
        case let .attach(payload, _):
            let merged = (snapshot.media + payload.optimisticMedia).uniquedByMemoryMediaID().sortedForMemoryDisplay()
            return self.record(record, media: merged, operation)
        case let .describe(descriptions):
            return self.record(
                from: record, operation: operation, syncStatus: .dirty, revision: snapshot.revision + 1,
                media: snapshot.media.map { $0.applying(descriptions, author: snapshot.ownerUserID) }
            )
        }
    }

    private func record(_ record: MemoryRecord, media: [MemoryMediaSnapshot], _ operation: SyncClientOperation)
        -> MemoryRecord {
        let visible = media.filter(\.isVisible)
        return self.record(
            from: record, operation: operation, syncStatus: .dirty,
            visibleMemoryMediaIDs: visible.map(\.memoryMediaID), visibleMediaAssetIDs: visible.map(\.mediaAssetID),
            media: media
        )
    }
}
