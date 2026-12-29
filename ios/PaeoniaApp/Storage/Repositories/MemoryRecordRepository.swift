import Foundation
import SwiftData

protocol MemoryRecordPersisting: Actor {
    func saveRemote(
        _ rows: [MemoryRemoteRow],
        ownerUserID: UUID,
        mergePolicy: MemoryRemoteMergePolicy
    ) async throws
    func saveLocal(_ record: MemoryRecord) async throws
    /// Refuses the record once a purge has ended the token.
    func saveLocal(_ record: MemoryRecord, privacyToken: LocalPrivacyWriteGuard.Token?) async throws
    /// Saves a new memory and the request that sends it, or neither. A memory that the person is
    /// told was not saved is then never sent.
    func saveLocal(
        _ record: MemoryRecord, sending requests: [PendingSyncOperationRequest],
        in queue: any PendingSyncOperationPersisting
    ) async throws
    func load(
        ownerUserID: UUID,
        includeHidden: Bool
    ) async throws -> [MemoryRecord]
    func load(
        ownerUserID: UUID,
        memoryID: UUID
    ) async throws -> MemoryRecord?
    /// Deletes this phone's copy of a memory the server never kept under that id.
    func remove(ownerUserID: UUID, memoryID: UUID) async throws
    /// Takes a memory that the person deleted before its first try off the phone and out of `queue`, with every
    /// write to it, in one save. Returns those writes, or none when a try can have reached the server, unless it
    /// `isKnownUnsent`.
    func removeUnsent(
        ownerUserID: UUID, memoryID: UUID, from queue: any PendingSyncOperationPersisting, isKnownUnsent: Bool
    ) async throws -> [PendingSyncOperationSnapshot]
}

extension MemoryRecordPersisting {
    func saveLocal(_ record: MemoryRecord, privacyToken: LocalPrivacyWriteGuard.Token?) async throws {
        if let privacyToken, !LocalPrivacyWriteGuard.shared.isCurrent(privacyToken) {
            throw LocalPrivacyWriteGuard.WriteError.purged
        }
        try await saveLocal(record)
    }

    func saveLocal(
        _ record: MemoryRecord, sending requests: [PendingSyncOperationRequest],
        in queue: any PendingSyncOperationPersisting
    ) async throws {
        try await saveInTurn(record, sending: requests, in: queue)
    }

    /// For a store and a queue that don't share a database. The requests go last, because only they
    /// leave the phone, and the memory is as it was again when the queue refuses them.
    func saveInTurn(
        _ record: MemoryRecord, sending requests: [PendingSyncOperationRequest],
        in queue: any PendingSyncOperationPersisting
    ) async throws {
        let (owner, memoryID) = (record.snapshot.ownerUserID, record.snapshot.memoryID)
        let before = try await load(ownerUserID: owner, memoryID: memoryID)
        try await saveLocal(record)
        do {
            try await queue.enqueue(requests)
        } catch {
            if let before {
                try await saveLocal(before)
            } else {
                try await remove(ownerUserID: owner, memoryID: memoryID)
            }
            throw error
        }
    }
}

nonisolated enum MemoryRemoteMergePolicy: Equatable, Sendable {
    /// Normal pull behavior: keep any local record that still has unsent changes.
    case preserveLocalChanges
    /// Accept the remote row even over local changes.
    case overwriteLocalChanges
}

actor SwiftDataMemoryRecordRepository: MemoryRecordPersisting {
    let container: ModelContainer
    private let mediaCache: (any MediaCacheEvicting)?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(container: ModelContainer, mediaCache: (any MediaCacheEvicting)? = MemoryMediaImageService.shared) {
        self.container = container
        self.mediaCache = mediaCache
    }

    func saveRemote(
        _ rows: [MemoryRemoteRow],
        ownerUserID: UUID,
        mergePolicy: MemoryRemoteMergePolicy = .preserveLocalChanges
    ) async throws {
        guard !rows.isEmpty else { return }
        if let cached = MemoryRecordCache.shared.value(for: container, ownerUserID: ownerUserID),
           allRowsUnchanged(rows, ownerUserID: ownerUserID, mergePolicy: mergePolicy, cached: cached) {
            return
        }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let (candidates, didChange) = try apply(rows, ownerUserID: ownerUserID, mergePolicy: mergePolicy, in: context)
        try await evictUnshown(candidates, ownerUserID: ownerUserID, in: context)
        if didChange {
            try context.save()
            MemoryRecordCache.shared.invalidate(container: container, ownerUserID: ownerUserID)
            LocalStoreChanges.post(.memories, ownerUserID: ownerUserID)
        }
    }

    func saveLocal(_ record: MemoryRecord) async throws {
        try await saveLocal(record, privacyToken: nil)
    }

    func saveLocal(_ record: MemoryRecord, privacyToken: LocalPrivacyWriteGuard.Token?) async throws {
        let owner = record.snapshot.ownerUserID
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let candidates = try apply(record, in: context)
        try await evictUnshown(candidates, ownerUserID: owner, in: context)
        try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: privacyToken) { try context.save() }
        MemoryRecordCache.shared.invalidate(container: container, ownerUserID: owner)
        LocalStoreChanges.post(.memories, ownerUserID: owner)
    }

    /// They are all rows in one database, so one save writes them.
    func saveLocal(
        _ record: MemoryRecord, sending requests: [PendingSyncOperationRequest],
        in queue: any PendingSyncOperationPersisting
    ) async throws {
        let owner = record.snapshot.ownerUserID
        guard let shared = queue as? SwiftDataPendingSyncOperationRepository, shared.container === container else {
            return try await saveInTurn(record, sending: requests, in: queue)
        }
        let context = ModelContext(container)
        context.autosaveEnabled = false
        let candidates = try apply(record, in: context)
        try await evictUnshown(candidates, ownerUserID: owner, in: context)
        try SwiftDataPendingSyncOperationRepository.save(requests, in: context)
        MemoryRecordCache.shared.invalidate(container: container, ownerUserID: owner)
        LocalStoreChanges.post(.memories, ownerUserID: owner)
    }

    private func allRowsUnchanged(
        _ rows: [MemoryRemoteRow],
        ownerUserID: UUID,
        mergePolicy: MemoryRemoteMergePolicy,
        cached: OwnerMemorySnapshot
    ) -> Bool {
        for row in rows {
            guard let existing = cached.byID[row.memoryID] else { return false }
            var remoteRecord = MemoryRecord(
                snapshot: row.snapshot(ownerUserID: ownerUserID),
                syncStatus: .clean,
                pendingOperationID: nil,
                conflictReason: nil,
                localUpdatedAt: row.syncUpdatedAt
            )
            if mergePolicy == .preserveLocalChanges, existing.syncStatus != .clean {
                guard existing.snapshot.deletedAt == nil,
                      remoteRecord.snapshot.isUnavailable || existing.snapshot.isUnavailable else { continue }
                remoteRecord.pendingOperationID = existing.pendingOperationID
                remoteRecord.syncStatus = existing.syncStatus
                remoteRecord.localUpdatedAt = existing.localUpdatedAt
            }
            if existing != remoteRecord {
                return false
            }
        }
        return true
    }

    /// Applies remote rows to `context` and returns the photos the memories they change stop showing,
    /// along with whether any stored row actually changed. Uses one batch fetch instead of N+1 queries.
    private func apply(
        _ rows: [MemoryRemoteRow],
        ownerUserID: UUID,
        mergePolicy: MemoryRemoteMergePolicy,
        in context: ModelContext
    ) throws -> (unshown: Set<UUID>, didChange: Bool) {
        let existingByID: [UUID: LocalMemoryRecord]
        if rows.count == 1, let only = rows.first {
            if let found = try fetch(ownerUserID: ownerUserID, memoryID: only.memoryID, in: context) {
                existingByID = [only.memoryID: found]
            } else {
                existingByID = [:]
            }
        } else {
            let descriptor = FetchDescriptor<LocalMemoryRecord>(
                predicate: #Predicate { record in
                    record.ownerUserID == ownerUserID
                }
            )
            let existing = try context.fetch(descriptor)
            var byID: [UUID: LocalMemoryRecord] = [:]
            byID.reserveCapacity(existing.count)
            for item in existing {
                byID[item.memoryID] = item
            }
            existingByID = byID
        }

        var unshownPhotos = Set<UUID>()
        var didChange = false
        for row in rows {
            var remoteRecord = MemoryRecord(
                snapshot: row.snapshot(ownerUserID: ownerUserID),
                syncStatus: .clean,
                pendingOperationID: nil,
                conflictReason: nil,
                localUpdatedAt: row.syncUpdatedAt
            )

            if let existing = existingByID[row.memoryID] {
                if mergePolicy == .preserveLocalChanges, existing.syncStatusRawValue != SyncRecordStatus.clean.rawValue {
                    // A queued edit is durable in the outbox. Keep its bookkeeping while replacing
                    // the stale decrypted snapshot, and allow a later key grant to fill it again.
                    // A memory that the person deleted stays hidden, whatever the phone can open.
                    guard existing.deletedAt == nil,
                          remoteRecord.snapshot.isUnavailable || existing.isUnavailable else { continue }
                    remoteRecord.pendingOperationID = existing.pendingOperationID
                    remoteRecord.syncStatus = SyncRecordStatus(rawValue: existing.syncStatusRawValue) ?? .clean
                    remoteRecord.localUpdatedAt = existing.localUpdatedAt
                }
                if isUnchanged(existing, comparedTo: remoteRecord) {
                    continue
                }
                unshownPhotos.formUnion(try photosNoLongerShown(by: existing, after: remoteRecord))
                try update(existing, from: remoteRecord)
                didChange = true
            } else {
                context.insert(try localRecord(from: remoteRecord))
                didChange = true
            }
        }
        return (unshownPhotos, didChange)
    }

    /// Fast equality check for unchanged remote sync rows so re-syncing hundreds of existing
    /// memories skips 7× JSON encoding and unnecessary SwiftData dirtying / SQLite commits.
    private func isUnchanged(_ existing: LocalMemoryRecord, comparedTo record: MemoryRecord) -> Bool {
        let snapshot = record.snapshot
        guard existing.revision == snapshot.revision,
              existing.syncUpdatedAt == snapshot.syncUpdatedAt,
              existing.updatedAt == snapshot.updatedAt,
              existing.createdAt == snapshot.createdAt,
              existing.deletedAt == snapshot.deletedAt,
              existing.moderationStatusRawValue == snapshot.moderationStatus.rawValue,
              existing.coupleID == snapshot.coupleID,
              existing.title == snapshot.title,
              existing.memoryDate == snapshot.memoryDate,
              existing.threadID == snapshot.threadID,
              existing.visitID == snapshot.visitID,
              existing.createdByUserID == snapshot.createdByUserID,
              existing.lastEditedByUserID == snapshot.lastEditedByUserID,
              existing.syncStatusRawValue == record.syncStatus.rawValue,
              existing.pendingOperationID == record.pendingOperationID,
              existing.conflictReason == record.conflictReason,
              existing.localUpdatedAt == record.localUpdatedAt
        else {
            return false
        }
        return matchesOptional(existing.ownNoteData, snapshot.ownNote)
            && matchesOptional(existing.partnerNoteData, snapshot.partnerNote)
            && matchesOptional(existing.placeData, snapshot.place)
            && matchesOptional(existing.callData, snapshot.call)
            && matchesRequired(existing.visibleMemoryMediaIDsData, snapshot.visibleMemoryMediaIDs)
            && matchesRequired(existing.visibleMediaAssetIDsData, snapshot.visibleMediaAssetIDs)
            && matchesRequired(existing.mediaData, snapshot.media)
    }

    private func matchesOptional<Value: Decodable & Equatable>(_ data: Data?, _ expected: Value?) -> Bool {
        guard let data else { return expected == nil }
        guard let expected else { return false }
        return (try? decoder.decode(Value.self, from: data)) == expected
    }

    private func matchesRequired<Value: Decodable & Equatable>(_ data: Data, _ expected: Value) -> Bool {
        (try? decoder.decode(Value.self, from: data)) == expected
    }

    /// Applies a local change to `context` and returns the photos the memory stops showing.
    private func apply(_ record: MemoryRecord, in context: ModelContext) throws -> Set<UUID> {
        guard let existing = try fetch(
            ownerUserID: record.snapshot.ownerUserID,
            memoryID: record.snapshot.memoryID,
            in: context
        ) else {
            context.insert(try localRecord(from: record))
            return []
        }
        // A delayed optimistic save must not resurrect an older readable copy.
        guard !existing.isUnavailable else { throw ContentProtectionError.missingKey }
        let unshownPhotos = try photosNoLongerShown(by: existing, after: record)
        try update(existing, from: record)
        return unshownPhotos
    }

    private func update(_ existing: LocalMemoryRecord, from record: MemoryRecord) throws {
        existing.update(
            from: record,
            ownNoteData: try encode(record.snapshot.ownNote),
            partnerNoteData: try encode(record.snapshot.partnerNote),
            visibleMemoryMediaIDsData: try encode(record.snapshot.visibleMemoryMediaIDs),
            visibleMediaAssetIDsData: try encode(record.snapshot.visibleMediaAssetIDs),
            mediaData: try encode(record.snapshot.media),
            placeData: try encode(record.snapshot.place),
            callData: try encode(record.snapshot.call)
        )
    }

    func load(
        ownerUserID: UUID,
        includeHidden: Bool = false
    ) throws -> [MemoryRecord] {
        let cached = try cachedOrFetchSnapshot(ownerUserID: ownerUserID)
        return includeHidden ? cached.all : cached.visible
    }

    private func cachedOrFetchSnapshot(ownerUserID: UUID) throws -> OwnerMemorySnapshot {
        if let cached = MemoryRecordCache.shared.value(for: container, ownerUserID: ownerUserID) {
            return cached
        }
        let writes = MemoryRecordCache.shared.writes
        let context = ModelContext(container)
        let all = try records(ownerUserID: ownerUserID, in: context)
        let snapshot = OwnerMemorySnapshot(all: all)
        MemoryRecordCache.shared.store(snapshot, for: container, ownerUserID: ownerUserID, readAt: writes)
        return snapshot
    }

    /// Includes the changes `context` has not saved yet.
    private func records(ownerUserID: UUID, in context: ModelContext) throws -> [MemoryRecord] {
        let descriptor = FetchDescriptor<LocalMemoryRecord>(
            predicate: #Predicate { record in
                record.ownerUserID == ownerUserID
            },
            sortBy: [
                SortDescriptor(\.memoryDate, order: .reverse),
                SortDescriptor(\.createdAt, order: .reverse),
                SortDescriptor(\.memoryID)
            ]
        )
        return try context.fetch(descriptor).map(record(from:))
    }

    func load(
        ownerUserID: UUID,
        memoryID: UUID
    ) throws -> MemoryRecord? {
        if let cached = MemoryRecordCache.shared.value(for: container, ownerUserID: ownerUserID) {
            return cached.byID[memoryID]
        }
        let context = ModelContext(container)
        guard let localRecord = try fetch(ownerUserID: ownerUserID, memoryID: memoryID, in: context) else {
            return nil
        }

        return try record(from: localRecord)
    }

    private func photosNoLongerShown(by existing: LocalMemoryRecord, after update: MemoryRecord) throws -> Set<UUID> {
        try shownMediaAssetIDs(of: existing).subtracting(update.snapshot.shownMediaAssetIDs)
    }

    /// Reads only the two media columns needed to compute shown assets instead of decoding all 7 JSON blobs.
    private func shownMediaAssetIDs(of local: LocalMemoryRecord) throws -> Set<UUID> {
        guard local.deletedAt == nil,
              local.moderationStatusRawValue == MemoryModerationStatus.visible.rawValue
        else {
            return []
        }
        let visibleIDs = try decode([UUID].self, from: local.visibleMediaAssetIDsData)
        let media = try decode([MemoryMediaSnapshot].self, from: local.mediaData)
        var shown = Set(visibleIDs)
        for item in media where item.isVisible {
            shown.insert(item.mediaAssetID)
            if let motion = item.motionAssetID { shown.insert(motion) }
        }
        return shown
    }

    /// A delete by either partner reaches this phone as a changed memory. The photos the
    /// change stops showing leave the photo cache before `context.save()`, so if the app ends in
    /// between, the change arrives again and evicts them again. A photo another memory still shows
    /// stays. Applying once in an unsaved `ModelContext` avoids running `apply` and encoding JSON twice.
    private func evictUnshown(
        _ candidates: Set<UUID>,
        ownerUserID: UUID,
        in context: ModelContext
    ) async throws {
        guard let mediaCache, !candidates.isEmpty else { return }
        let visibleStatus = MemoryModerationStatus.visible.rawValue
        let descriptor = FetchDescriptor<LocalMemoryRecord>(
            predicate: #Predicate { record in
                record.ownerUserID == ownerUserID
                    && record.deletedAt == nil
                    && record.moderationStatusRawValue == visibleStatus
            }
        )
        let visibleRecords = try context.fetch(descriptor)
        var stillShown = Set<UUID>()
        for local in visibleRecords {
            stillShown.formUnion(try shownMediaAssetIDs(of: local))
        }
        let unshown = candidates.subtracting(stillShown)
        if !unshown.isEmpty {
            await mediaCache.evict(mediaAssetIDs: Array(unshown))
        }
    }

    func remove(ownerUserID: UUID, memoryID: UUID) async throws {
        let context = ModelContext(container)
        context.autosaveEnabled = false
        guard let localRecord = try fetch(ownerUserID: ownerUserID, memoryID: memoryID, in: context) else { return }
        let shown = try record(from: localRecord).snapshot.shownMediaAssetIDs
        context.delete(localRecord)
        try await evictUnshown(shown, ownerUserID: ownerUserID, in: context)
        try context.save()
        MemoryRecordCache.shared.invalidate(container: container, ownerUserID: ownerUserID)
        LocalStoreChanges.post(.memories, ownerUserID: ownerUserID)
    }

    private func localRecord(from record: MemoryRecord) throws -> LocalMemoryRecord {
        try LocalMemoryRecord(
            record: record,
            ownNoteData: encode(record.snapshot.ownNote),
            partnerNoteData: encode(record.snapshot.partnerNote),
            visibleMemoryMediaIDsData: encode(record.snapshot.visibleMemoryMediaIDs),
            visibleMediaAssetIDsData: encode(record.snapshot.visibleMediaAssetIDs),
            mediaData: encode(record.snapshot.media),
            placeData: encode(record.snapshot.place),
            callData: encode(record.snapshot.call)
        )
    }

    private func record(from local: LocalMemoryRecord) throws -> MemoryRecord {
        MemoryRecord(
            snapshot: MemorySnapshot(
                ownerUserID: local.ownerUserID,
                memoryID: local.memoryID,
                coupleID: local.coupleID,
                title: local.title,
                memoryDate: local.memoryDate,
                place: try decode(MemoryPlace.self, from: local.placeData),
                createdByUserID: local.createdByUserID,
                lastEditedByUserID: local.lastEditedByUserID,
                revision: local.revision,
                moderationStatus: MemoryModerationStatus(rawValue: local.moderationStatusRawValue),
                deletedAt: local.deletedAt,
                createdAt: local.createdAt,
                updatedAt: local.updatedAt,
                syncUpdatedAt: local.syncUpdatedAt,
                ownNote: try decode(MemoryNoteSnapshot.self, from: local.ownNoteData),
                partnerNote: try decode(MemoryNoteSnapshot.self, from: local.partnerNoteData),
                visibleMemoryMediaIDs: try decode([UUID].self, from: local.visibleMemoryMediaIDsData),
                visibleMediaAssetIDs: try decode([UUID].self, from: local.visibleMediaAssetIDsData),
                media: try decode([MemoryMediaSnapshot].self, from: local.mediaData),
                threadID: local.threadID,
                visitID: local.visitID,
                call: try decode(MemoryCall.self, from: local.callData)
            ),
            syncStatus: SyncRecordStatus(rawValue: local.syncStatusRawValue) ?? .clean,
            pendingOperationID: local.pendingOperationID,
            conflictReason: local.conflictReason,
            localUpdatedAt: local.localUpdatedAt
        )
    }

    private func fetch(
        ownerUserID: UUID,
        memoryID: UUID,
        in context: ModelContext
    ) throws -> LocalMemoryRecord? {
        let storageKey = LocalMemoryRecord.storageKey(ownerUserID: ownerUserID, memoryID: memoryID)
        var descriptor = FetchDescriptor<LocalMemoryRecord>(
            predicate: #Predicate { record in
                record.storageKey == storageKey
            }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func encode<Value: Encodable>(_ value: Value) throws -> Data {
        try encoder.encode(value)
    }

    private func encode<Value: Encodable>(_ value: Value?) throws -> Data? {
        guard let value else {
            return nil
        }

        return try encoder.encode(value)
    }

    private func decode<Value: Decodable>(
        _ type: Value.Type,
        from data: Data?
    ) throws -> Value? {
        guard let data else {
            return nil
        }

        return try decoder.decode(type, from: data)
    }

    private func decode<Value: Decodable>(
        _ type: Value.Type,
        from data: Data
    ) throws -> Value {
        try decoder.decode(type, from: data)
    }
}

actor InMemoryMemoryRecordRepository: MemoryRecordPersisting {
    private var records: [String: MemoryRecord] = [:]

    func saveRemote(
        _ rows: [MemoryRemoteRow],
        ownerUserID: UUID,
        mergePolicy: MemoryRemoteMergePolicy = .preserveLocalChanges
    ) throws {
        for row in rows {
            let key = key(ownerUserID: ownerUserID, memoryID: row.memoryID)
            let snapshot = row.snapshot(ownerUserID: ownerUserID)
            if var existing = records[key], mergePolicy == .preserveLocalChanges, existing.syncStatus != .clean {
                if existing.snapshot.deletedAt == nil, snapshot.isUnavailable || existing.snapshot.isUnavailable {
                    existing.snapshot = snapshot
                    existing.conflictReason = nil
                    records[key] = existing
                }
                continue
            }
            records[key] = MemoryRecord(
                snapshot: snapshot,
                syncStatus: .clean,
                pendingOperationID: nil,
                conflictReason: nil,
                localUpdatedAt: row.syncUpdatedAt
            )
        }
        LocalStoreChanges.post(.memories, ownerUserID: ownerUserID)
    }

    func saveLocal(_ record: MemoryRecord) throws {
        let storageKey = key(ownerUserID: record.snapshot.ownerUserID, memoryID: record.snapshot.memoryID)
        guard records[storageKey]?.snapshot.isUnavailable != true else { throw ContentProtectionError.missingKey }
        records[storageKey] = record
        LocalStoreChanges.post(.memories, ownerUserID: record.snapshot.ownerUserID)
    }

    func load(
        ownerUserID: UUID,
        includeHidden: Bool = false
    ) throws -> [MemoryRecord] {
        records.values
            .filter { $0.snapshot.ownerUserID == ownerUserID }
            .filter { includeHidden || $0.snapshot.isVisible }
            .sorted { lhs, rhs in
                if lhs.snapshot.memoryDate != rhs.snapshot.memoryDate {
                    return lhs.snapshot.memoryDate > rhs.snapshot.memoryDate
                }
                if lhs.snapshot.createdAt != rhs.snapshot.createdAt {
                    return lhs.snapshot.createdAt > rhs.snapshot.createdAt
                }
                return lhs.snapshot.memoryID.uuidString < rhs.snapshot.memoryID.uuidString
            }
    }

    func load(
        ownerUserID: UUID,
        memoryID: UUID
    ) throws -> MemoryRecord? {
        records[key(ownerUserID: ownerUserID, memoryID: memoryID)]
    }

    func remove(ownerUserID: UUID, memoryID: UUID) {
        records[key(ownerUserID: ownerUserID, memoryID: memoryID)] = nil
        LocalStoreChanges.post(.memories, ownerUserID: ownerUserID)
    }

    private func key(ownerUserID: UUID, memoryID: UUID) -> String {
        LocalMemoryRecord.storageKey(ownerUserID: ownerUserID, memoryID: memoryID)
    }
}

extension LocalMemoryRecord {
    nonisolated var isUnavailable: Bool {
        deletedAt == nil && moderationStatusRawValue == MemoryModerationStatus.visible.rawValue && title == nil
    }
}

extension SwiftDataMemoryRecordRepository {
    /// Runs in the same transaction as rewinding the feed after losing a key. Keep the row
    /// identity and outbox separately recoverable. The caller clears the media files, and
    /// `MemoryRecordCache` after it saves.
    nonisolated static func redactHistory(owner: UUID, couple: UUID?, in context: ModelContext) throws {
        let rows = FetchDescriptor<LocalMemoryRecord>(predicate: #Predicate { $0.ownerUserID == owner })
        let encodedEmptyIDs = try JSONEncoder().encode([UUID]())
        let encodedEmptyMedia = try JSONEncoder().encode([MemoryMediaSnapshot]())
        for row in try context.fetch(rows) where couple == nil || row.coupleID == couple {
            row.title = nil
            row.ownNoteData = nil
            row.partnerNoteData = nil
            row.visibleMemoryMediaIDsData = encodedEmptyIDs
            row.visibleMediaAssetIDsData = encodedEmptyIDs
            row.mediaData = encodedEmptyMedia
            row.placeData = nil
            row.callData = nil
            row.threadID = nil
            row.conflictReason = nil
        }
    }
}
