import Foundation

extension UpdateMemoryOperationPayload {
    /// This edit replayed on top of the server's current memory, which it then starts from. A field
    /// the edit changed keeps the edit's value; a field it left alone takes the server's value,
    /// so the partner's change to it survives.
    nonisolated func rebased(onto row: MemoryRemoteRow) -> UpdateMemoryOperationPayload {
        let changedTitle = title != baseTitle
        let changedDate = memoryDate != baseMemoryDate
        return UpdateMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: row.revision,
            title: changedTitle ? title : (row.title ?? title),
            memoryDate: changedDate ? memoryDate : row.memoryDate,
            baseTitle: row.title,
            baseMemoryDate: row.memoryDate,
            photoDescriptions: photoDescriptions
        )
    }

    nonisolated func describing(_ descriptions: [MemoryPhotoDescription]) -> UpdateMemoryOperationPayload {
        UpdateMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: expectedRevision,
            title: title,
            memoryDate: memoryDate,
            baseTitle: baseTitle,
            baseMemoryDate: baseMemoryDate,
            photoDescriptions: descriptions
        )
    }
}

extension UpdateMemoryPendingOperationHandler {
    /// Keeps the descriptions of the person's photos that the memory has or that a queued attach adds.
    nonisolated func describable(
        _ descriptions: [MemoryPhotoDescription],
        on row: MemoryRemoteRow,
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> [MemoryPhotoDescription] {
        let owner = operation.ownerUserID
        var photos = Set(
            row.memoryMediaStates.map(\.snapshot).filter { $0.ownerUserID == owner && $0.isVisible }.map(\.mediaAssetID)
        )
        for attach in try await context.pendingOperationStore.inFlightOperations(
            ownerUserID: owner, kind: .attachMemoryMedia
        ) {
            guard let queued = try? JSONDecoder().decode(
                AttachMemoryMediaOperationPayload.self, from: attach.requestData ?? Data()
            ), queued.memoryID == row.memoryID else { continue }
            photos.formUnion(queued.mediaAssetIDs)
        }
        return descriptions.filter { photos.contains($0.mediaAssetID) }
    }
}

extension MemoryRemoteRow {
    /// Whether the memory still exists for the couple on the server.
    nonisolated var isVisibleMemory: Bool {
        deletedAt == nil && moderationStatus == .visible
    }
}

/// Shared steps for the memory outbox handlers: pulling the server copy after a
/// write, finding one memory's server row, and settling refused writes.
enum MemoryPendingOperationRefresh {
    /// Pulls the server copy after an accepted write. The written memory's local record
    /// is replaced only once none of its other writes is still waiting to be sent: an
    /// older write waiting to retry (say, a place after a network error) keeps showing
    /// until it goes through, and the last write to finish brings the record up to date.
    nonisolated static func succeeded(
        _ operation: PendingSyncOperationSnapshot,
        gateway: any MemoryGateway,
        memoryStore: any MemoryRecordPersisting,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        try await refresh(
            gateway: gateway,
            memoryStore: memoryStore,
            ownerUserID: operation.ownerUserID,
            confirmed: operation,
            context: context
        )
        return .succeeded
    }

    /// Reads the written memory again and saves the server's copy.
    nonisolated static func refresh(
        gateway: any MemoryGateway,
        memoryStore: any MemoryRecordPersisting,
        ownerUserID: UUID,
        confirmed operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws {
        let pendingStore = context.pendingOperationStore
        guard let memoryID = operation.requestData.flatMap(memoryID(in:)),
              let row = try await gateway.loadMemory(id: memoryID) else { return }
        // Read right before saving, so a write queued meanwhile counts too. A refused change shows until the
        // person sends it again or replaces it.
        let refused = try await refusedWrites(on: memoryID, owner: ownerUserID, in: pendingStore)
        let isStillWriting = try await hasOtherWrites(to: memoryID, than: operation, in: pendingStore)
            || (row.isVisibleMemory && !refused.isEmpty)
        try await memoryStore.saveRemote(
            [row],
            ownerUserID: ownerUserID,
            mergePolicy: isStillWriting ? .preserveLocalChanges : .overwriteLocalChanges
        )
        if !row.isVisibleMemory { try await discard(refused, in: pendingStore, encryption: context.encryption) }
    }

    /// Every kind of queued memory write. Each payload names its memory as `memoryID`.
    nonisolated static let memoryWriteKinds: [SyncPendingOperationKind] = [
        .createMemory, .updateMemory, .setMemoryPlace, .hideMemory, .upsertMemoryNote, .deleteMemoryNote,
        .attachMemoryMedia, .removeMemoryMedia,
    ]

    private nonisolated struct QueuedMemoryID: Decodable {
        let memoryID: UUID
    }

    nonisolated static func memoryID(in requestData: Data) -> UUID? {
        try? JSONDecoder().decode(QueuedMemoryID.self, from: requestData).memoryID
    }

    /// Whether a write to the memory other than `operation` is still queued or sending.
    nonisolated static func hasOtherWrites(
        to memoryID: UUID,
        than operation: PendingSyncOperationSnapshot,
        in pendingStore: any PendingSyncOperationPersisting
    ) async throws -> Bool {
        for kind in memoryWriteKinds {
            let pending = try await pendingStore.inFlightOperations(ownerUserID: operation.ownerUserID, kind: kind)
            let isWriting = pending.contains { other in
                other.operation.id != operation.operation.id
                    && other.requestData.flatMap(memoryID(in:)) == memoryID
            }
            if isWriting { return true }
        }
        return false
    }

    /// An older write of the same kind to the same memory that hasn't gone through yet,
    /// usually one waiting to retry after a network error. The outbox moves on to newer
    /// writes meanwhile, so without this check the older edit would land last and
    /// replace the newer one.
    nonisolated static func olderPendingWrite(
        before operation: PendingSyncOperationSnapshot,
        memoryID: UUID,
        context: SyncContext,
        memoryIDIn: (Data) -> UUID?
    ) async throws -> PendingSyncOperationSnapshot? {
        guard let kind = operation.operationKind else { return nil }
        let pending = try await context.pendingOperationStore.inFlightOperations(
            ownerUserID: operation.ownerUserID,
            kind: kind
        )
        let current = operation.operation
        return pending.first { other in
            other.operation.id != current.id && other.isOlder(than: operation)
                && other.requestData.flatMap(memoryIDIn) == memoryID
        }
    }

    private nonisolated struct QueuedPhotos: Decodable {
        let optimisticMedia: [MemoryMediaSnapshot]
    }

    /// The queued write that adds the photo, alone or with its new memory, if it hasn't gone through yet.
    nonisolated static func pendingAdd(
        of memoryMediaID: UUID, _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSnapshot? {
        for kind in [SyncPendingOperationKind.createMemory, .attachMemoryMedia] {
            let adding = try await context.pendingOperationStore
                .inFlightOperations(ownerUserID: operation.ownerUserID, kind: kind)
                .first { add in
                    let photos = add.requestData.flatMap { try? JSONDecoder().decode(QueuedPhotos.self, from: $0) }
                    return photos?.optimisticMedia.contains { $0.memoryMediaID == memoryMediaID } == true
                }
            if let adding { return adding }
        }
        return nil
    }

    /// The photos the person removed whose removal hasn't gone through yet.
    nonisolated static func removedPhotoIDs(_ ownerUserID: UUID, context: SyncContext) async throws -> Set<UUID> {
        let removals = try await context.pendingOperationStore
            .inFlightOperations(ownerUserID: ownerUserID, kind: .removeMemoryMedia)
        return Set(removals.compactMap { removal in
            removal.requestData.flatMap {
                try? JSONDecoder().decode(RemoveMemoryMediaOperationPayload.self, from: $0).memoryMediaID
            }
        })
    }

    /// When to try a write again that waits for `older`: right after the older one's own
    /// retry, or in a few seconds if it is being sent now.
    nonisolated static func retryDate(after older: PendingSyncOperationSnapshot) -> Date {
        older.nextRetryAt ?? Date().addingTimeInterval(5)
    }

    /// A placeholder cannot tell us whether a photo or note was removed, or provide a base for an edit.
    private nonisolated static func readable(_ row: MemoryRemoteRow) throws -> MemoryRemoteRow {
        guard !row.isVisibleMemory || row.title != nil else { throw ContentProtectionError.missingKey }
        return row
    }

    /// The server's current row for one memory, or nil if the server doesn't have it
    /// (for example, its create hasn't been sent yet).
    nonisolated static func serverRow(memoryID: UUID, gateway: any MemoryGateway) async throws -> MemoryRemoteRow? {
        try await gateway.loadMemory(id: memoryID).map(readable)
    }

    // swiftlint:disable function_parameter_count
    /// After the server refused a write: when the memory is gone there, show that on
    /// this device and stop retrying. When it will never take the write as it is
    /// (`MemoryRefusal`), stop retrying too, so newer edits to the memory stop waiting
    /// behind it. The memory then shows as not sent, and the person can change it or try
    /// again. Otherwise (no access right now, or the memory's create hasn't reached the
    /// server yet) the error is thrown so the write retries.
    nonisolated static func settleRejectedWrite(
        _ error: any Error,
        memoryID: UUID,
        _ operation: PendingSyncOperationSnapshot,
        gateway: any MemoryGateway,
        memoryStore: any MemoryRecordPersisting,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
    // swiftlint:enable function_parameter_count
        guard isServerRejection(error) || error is MemoryRefusal else { throw error }
        if isReplayOfRebasedWrite(error) {
            return try await succeeded(operation, gateway: gateway, memoryStore: memoryStore, context: context)
        }
        guard let row = try await serverRow(memoryID: memoryID, gateway: gateway) else {
            throw error
        }
        guard row.isVisibleMemory else {
            return try await acceptRemoval(row, operation, memoryStore: memoryStore, context: context)
        }
        guard let refusal = MemoryRefusal(error) else { throw error }
        if try await isReplaced(operation, on: memoryID, context: context) {
            return .terminalFailure("A newer change took the place of a refused one")
        }
        return .refused(refusal.rawValue)
    }

    nonisolated static func acceptRemoval(
        _ row: MemoryRemoteRow,
        _ operation: PendingSyncOperationSnapshot,
        memoryStore: any MemoryRecordPersisting,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        try await memoryStore.saveRemote(
            [row],
            ownerUserID: operation.ownerUserID,
            mergePolicy: .overwriteLocalChanges
        )
        let store = context.pendingOperationStore
        try await discard(
            refusedWrites(on: row.memoryID, owner: operation.ownerUserID, in: store), in: store,
            encryption: context.encryption
        )
        return .terminalFailure("Memory no longer exists")
    }

    nonisolated static func isMemoryConflict(_ error: any Error) -> Bool {
        let description = String(describing: error).lowercased()
        return description.contains("revision conflict") || description.contains("40001")
    }

    /// The backend ran the function and refused the write, as opposed to a network or
    /// sign-in failure.
    nonisolated static func isServerRejection(_ error: any Error) -> Bool {
        guard case let PaeoniaConvexError.server(code, _) = error else { return false }
        return code != PaeoniaConvexError.tooManyRequestsCode && !PendingSyncAccess.waitsForAccess(error)
    }

    /// A rebased resend reuses the operation id with a different request. If its
    /// response was lost, the next retry sends the original request and the server
    /// reports a hash mismatch, which means this operation already went through.
    nonisolated static func isReplayOfRebasedWrite(_ error: any Error) -> Bool {
        String(describing: error).lowercased().contains("replay hash mismatch")
    }
}

extension MemoryRecordPersisting {
    /// Existing outbox payloads stay intact while the corresponding memory cannot be opened.
    func requireAvailable(_ memoryID: UUID, for operation: PendingSyncOperationSnapshot) async throws {
        let cached = try await load(ownerUserID: operation.ownerUserID, memoryID: memoryID)
        guard cached?.snapshot.isUnavailable != true else { throw ContentProtectionError.missingKey }
    }
}
