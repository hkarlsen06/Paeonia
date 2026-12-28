import Foundation

// These mirror `MemoryDataServicing`, which mirrors the backend functions' arguments.
// swiftlint:disable function_parameter_count
extension MemoryDataService {
    func createMemory(
        ownerUserID: UUID,
        coupleID: UUID,
        memoryID: UUID = UUID(),
        title: String,
        memoryDate: String,
        noteBody: String?,
        optimisticMedia: [MemoryMediaSnapshot] = [],
        uploads: [MemoryQueuedUpload] = [],
        place: MemoryPlace? = nil,
        visitID: UUID? = nil,
        callID: UUID? = nil,
        operation: SyncClientOperation,
        privacyToken: LocalPrivacyWriteGuard.Token? = nil
    ) async throws -> MemoryRecord {
        let normalizedNote = Self.normalizedOptional(noteBody)
        guard normalizedNote != nil || !optimisticMedia.isEmpty else {
            throw MemoryDataServiceError.missingCreateContent
        }
        let normalizedTitle = try Self.validTitle(title)
        if let normalizedNote, Self.isOverLimit(normalizedNote, Self.noteCharacterLimit) {
            throw MemoryDataServiceError.noteTooLong
        }
        let normalizedPlace = try Self.normalizedPlace(place)

        let payload = CreateMemoryOperationPayload(
            memoryID: memoryID,
            coupleID: coupleID,
            title: normalizedTitle,
            memoryDate: memoryDate,
            noteBody: normalizedNote,
            mediaAssetIDs: optimisticMedia.map(\.mediaAssetID),
            optimisticMedia: optimisticMedia,
            place: normalizedPlace,
            visitID: visitID,
            callID: callID,
            uploads: uploads
        )

        return try await queueCreation(
            payload, ownerUserID: ownerUserID, operation: operation, privacyToken: privacyToken
        )
    }

    @discardableResult
    func queueCreation(
        _ payload: CreateMemoryOperationPayload, ownerUserID: UUID, operation: SyncClientOperation,
        privacyToken: LocalPrivacyWriteGuard.Token? = nil
    ) async throws -> MemoryRecord {
        if payload.joinedFrom != nil,
           let prior = try await memoryStore.load(ownerUserID: ownerUserID, memoryID: payload.memoryID) {
            guard prior.snapshot.coupleID == payload.coupleID else { throw ContentProtectionError.wrongContext }
            return prior
        }
        let request = try request(
            ownerUserID: ownerUserID,
            operation: operation,
            kind: .createMemory,
            scope: "memory:\(payload.memoryID.uuidString.lowercased())",
            payload: payload,
            privacyToken: privacyToken
        )
        let record = Self.createdMemory(payload, ownerUserID: ownerUserID, operation: operation)
        try await memoryStore.saveLocal(record, sending: request, in: pendingOperationStore)
        return record
    }

    private static func createdMemory(
        _ payload: CreateMemoryOperationPayload, ownerUserID: UUID, operation: SyncClientOperation
    ) -> MemoryRecord {
        let now = operation.localCreatedAt
        return MemoryRecord(
            snapshot: MemorySnapshot(
                ownerUserID: ownerUserID,
                memoryID: payload.memoryID,
                coupleID: payload.coupleID,
                title: payload.title,
                memoryDate: payload.memoryDate,
                place: payload.place,
                createdByUserID: ownerUserID,
                lastEditedByUserID: ownerUserID,
                revision: 1,
                moderationStatus: .visible,
                deletedAt: nil,
                createdAt: now,
                updatedAt: now,
                syncUpdatedAt: now,
                ownNote: payload.noteBody.map {
                    MemoryNoteSnapshot(
                        noteID: nil,
                        userID: ownerUserID,
                        body: $0,
                        revision: 1,
                        updatedAt: now,
                        deletedAt: nil,
                        moderationStatus: .visible
                    )
                },
                partnerNote: nil,
                visibleMemoryMediaIDs: payload.optimisticMedia.filter(\.isVisible).map(\.memoryMediaID),
                visibleMediaAssetIDs: payload.optimisticMedia.filter(\.isVisible).map(\.mediaAssetID),
                media: payload.optimisticMedia,
                threadID: nil,
                visitID: payload.visitID
            ),
            syncStatus: .dirty,
            pendingOperationID: operation.id,
            localUpdatedAt: now
        )
    }

    func updateMemory(
        ownerUserID: UUID,
        memoryID: UUID,
        expectedRevision: Int,
        title: String,
        memoryDate: String,
        photoDescriptions: [MemoryPhotoDescription] = [],
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        let existing = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
        let normalizedTitle = try Self.validTitle(title)

        // The caller decided which fields to keep from the record it read. If that
        // record changed since, its untouched fields may now hold the partner's newer
        // values, which this edit would quietly undo.
        guard existing.snapshot.revision == expectedRevision else {
            throw MemoryDataServiceError.staleRevision
        }
        let resolvedRevision = existing.snapshot.revision
        let refused = try await refusedChanges([.updateMemory], on: memoryID, ownerUserID: ownerUserID)
        let payload = try UpdateMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: resolvedRevision,
            title: normalizedTitle,
            memoryDate: memoryDate,
            baseTitle: existing.snapshot.title,
            baseMemoryDate: existing.snapshot.memoryDate,
            photoDescriptions: photoDescriptions
        ).including(refused.map {
            try JSONDecoder().decodeQueuedPayload(UpdateMemoryOperationPayload.self, from: $0.requestData ?? Data())
        })
        let next = record(
            from: existing,
            operation: operation,
            syncStatus: .dirty,
            title: payload.title,
            memoryDate: payload.memoryDate,
            revision: resolvedRevision + 1,
            lastEditedByUserID: ownerUserID,
            media: existing.snapshot.media.map { $0.applying(photoDescriptions, author: ownerUserID) }
        )

        try await enqueue(
            ownerUserID: ownerUserID,
            operation: operation,
            kind: .updateMemory,
            scope: "memory:\(memoryID.uuidString.lowercased())",
            payload: payload,
            replacing: refused
        )
        try await cacheQueuedRecord(next)
        return next
    }

    /// Puts `edit` in line in place of `write`, which is being sent and which the server turned down. The
    /// server looks for a write it already took before it looks at anything else, so it made nothing of
    /// `write`, and the edit can't be done twice.
    func replace(_ write: PendingSyncOperationSnapshot, with edit: UpdateMemoryOperationPayload) async throws {
        let token = LocalPrivacyWriteGuard.shared.ownWorkToken(ownerUserID: write.ownerUserID)
        await MemoryWriteLock.shared.take([edit.memoryID])
        defer { MemoryWriteLock.shared.release([edit.memoryID]) }
        // "Try again" can have replaced it meanwhile.
        guard try await pendingOperationStore.isSending(write) else { return }
        try await enqueue(
            ownerUserID: write.ownerUserID, operation: write.operation.inTheSamePlace(), kind: .updateMemory,
            scope: "memory:\(edit.memoryID.uuidString.lowercased())", payload: edit, replacing: [write],
            privacyToken: token
        )
    }

    /// Sets or clears the memory's place. It needs no revision: the server keeps the
    /// newest place, and a title edit never conflicts with it.
    func setMemoryPlace(
        ownerUserID: UUID,
        memoryID: UUID,
        place: MemoryPlace?,
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        let normalizedPlace = try Self.normalizedPlace(place)
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        let existing = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
        let payload = SetMemoryPlaceOperationPayload(memoryID: memoryID, place: normalizedPlace)
        let next = record(
            from: existing,
            operation: operation,
            syncStatus: .dirty,
            place: .some(normalizedPlace),
            lastEditedByUserID: ownerUserID
        )

        try await enqueue(
            ownerUserID: ownerUserID,
            operation: operation,
            kind: .setMemoryPlace,
            scope: "memory-place:\(memoryID.uuidString.lowercased())",
            payload: payload,
            replacing: refusedChanges([.setMemoryPlace], on: memoryID, ownerUserID: ownerUserID)
        )
        try await cacheQueuedRecord(next)
        return next
    }

    func hideMemory(
        ownerUserID: UUID,
        memoryID: UUID,
        expectedRevision: Int,
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        let existing = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
        let resolvedRevision = max(expectedRevision, existing.snapshot.revision)
        let payload = HideMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: resolvedRevision
        )
        let next = record(
            from: existing,
            operation: operation,
            syncStatus: .pendingDelete,
            revision: resolvedRevision + 1,
            deletedAt: operation.localCreatedAt,
            lastEditedByUserID: ownerUserID
        )

        try await enqueue(
            ownerUserID: ownerUserID,
            operation: operation,
            kind: .hideMemory,
            scope: "memory:\(memoryID.uuidString.lowercased())",
            payload: payload
        )
        try await memoryStore.saveLocal(next)
        return next
    }

    func upsertMemoryNote(
        ownerUserID: UUID,
        memoryID: UUID,
        expectedRevision: Int?,
        body: String,
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        let normalizedBody = try Self.validNote(body)

        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        let existing = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
        let resolvedRevision = max(expectedRevision ?? 0, existing.snapshot.ownNote?.revision ?? 0)
        let nextNoteRevision = resolvedRevision == 0 ? 1 : resolvedRevision + 1
        let payload = UpsertMemoryNoteOperationPayload(
            memoryID: memoryID,
            expectedRevision: resolvedRevision,
            body: normalizedBody
        )
        let ownNote = MemoryNoteSnapshot(
            noteID: existing.snapshot.ownNote?.noteID,
            userID: ownerUserID,
            body: normalizedBody,
            revision: nextNoteRevision,
            updatedAt: operation.localCreatedAt,
            deletedAt: nil,
            moderationStatus: .visible
        )
        let next = record(
            from: existing,
            operation: operation,
            syncStatus: .dirty,
            ownNote: ownNote
        )

        try await enqueue(
            ownerUserID: ownerUserID,
            operation: operation,
            kind: .upsertMemoryNote,
            scope: "memory-note:\(memoryID.uuidString.lowercased())",
            payload: payload,
            replacing: refusedChanges([.upsertMemoryNote, .deleteMemoryNote], on: memoryID, ownerUserID: ownerUserID)
        )
        try await cacheQueuedRecord(next)
        return next
    }

    func attachMemoryMedia(
        ownerUserID: UUID,
        memoryID: UUID,
        optimisticMedia: [MemoryMediaSnapshot],
        uploads: [MemoryQueuedUpload] = [],
        callID: UUID? = nil,
        operation: SyncClientOperation,
        privacyToken: LocalPrivacyWriteGuard.Token? = nil
    ) async throws -> MemoryRecord {
        guard !optimisticMedia.isEmpty else {
            throw MemoryDataServiceError.emptyMediaAttachment
        }

        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        let existing = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
        let payload = AttachMemoryMediaOperationPayload(
            memoryID: memoryID,
            mediaAssetIDs: optimisticMedia.map(\.mediaAssetID),
            optimisticMedia: optimisticMedia,
            callID: callID,
            uploads: uploads
        )
        let mergedMedia = (existing.snapshot.media + optimisticMedia)
            .uniquedByMemoryMediaID()
            .sortedForMemoryDisplay()
        let next = record(
            from: existing,
            operation: operation,
            syncStatus: .dirty,
            visibleMemoryMediaIDs: mergedMedia.filter(\.isVisible).map(\.memoryMediaID),
            visibleMediaAssetIDs: mergedMedia.filter(\.isVisible).map(\.mediaAssetID),
            media: mergedMedia
        )

        try await enqueue(
            ownerUserID: ownerUserID,
            operation: operation,
            kind: .attachMemoryMedia,
            scope: "memory-media:\(memoryID.uuidString.lowercased())",
            payload: payload,
            privacyToken: privacyToken
        )
        try await cacheQueuedRecord(next, privacyToken: privacyToken)
        return next
    }

    func removeMemoryMedia(
        ownerUserID: UUID,
        memoryID: UUID,
        memoryMediaID: UUID,
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        let existing = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
        let payload = RemoveMemoryMediaOperationPayload(
            memoryID: memoryID,
            memoryMediaID: memoryMediaID
        )
        let media = existing.snapshot.media.map { item in
            item.memoryMediaID == memoryMediaID ? item.removed(at: operation.localCreatedAt) : item
        }
        let next = record(
            from: existing,
            operation: operation,
            syncStatus: .dirty,
            visibleMemoryMediaIDs: media.filter(\.isVisible).map(\.memoryMediaID),
            visibleMediaAssetIDs: media.filter(\.isVisible).map(\.mediaAssetID),
            media: media
        )

        try await enqueue(
            ownerUserID: ownerUserID,
            operation: operation,
            kind: .removeMemoryMedia,
            scope: "memory-media:\(memoryMediaID.uuidString.lowercased())",
            payload: payload
        )
        try await cacheQueuedRecord(next)
        return next
    }
}
// swiftlint:enable function_parameter_count
