import Foundation

nonisolated extension HideMemoryPendingOperationHandler {
    /// The person confirmed the delete, so it goes again over an edit the partner made in the meantime. Returns
    /// true when the memory was already gone, and nothing is left of it here.
    func settleRefused(
        _ error: any Error, _ payload: HideMemoryOperationPayload, _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> Bool {
        let refresh = MemoryPendingOperationRefresh.self
        guard refresh.isServerRejection(error) else { throw error }
        guard let row = try await refresh.serverRow(memoryID: payload.memoryID, gateway: gateway) else {
            guard try await refresh.discardMissingMemory(
                payload.memoryID, operation, gateway: gateway, memoryStore: memoryStore, context: context
            ) else { throw error }
            return true
        }
        guard row.isVisibleMemory else {
            try await memoryStore.saveRemote(
                [row], ownerUserID: operation.ownerUserID, mergePolicy: .overwriteLocalChanges
            )
            try await refresh.discardStoppedWrites(
                to: payload.memoryID, operation, gateway: gateway, context: context
            )
            return true
        }
        guard refresh.isMemoryConflict(error) else { throw error }
        _ = try await gateway.hideMemory(
            HideMemoryOperationPayload(memoryID: payload.memoryID, expectedRevision: row.revision),
            operation: operation.operation
        )
        return false
    }
}

extension MemoryPendingOperationRefresh {
    /// The person deleted a new memory that the server can't have: this phone has not tried to send it yet, or it
    /// `isKnownUnsent`. Nobody else has seen it, so nothing of it goes to the server. Returns false for any other
    /// memory, which goes there with its deletion behind it.
    nonisolated static func discardUnsentMemory(
        _ memoryID: UUID, owner: UUID, memoryStore: any MemoryRecordPersisting,
        pendingStore: any PendingSyncOperationPersisting, encryption: PaeoniaEncryption, isKnownUnsent: Bool = false
    ) async throws -> Bool {
        let writes = try await memoryStore.removeUnsent(
            ownerUserID: owner, memoryID: memoryID, from: pendingStore, isKnownUnsent: isKnownUnsent
        )
        // If the app closes before this, `OutgoingMediaSweep` deletes the files.
        MemoryQueuedUploads.deleteFiles(of: writes.flatMap(MemoryQueuedUploads.uploads(in:)))
        encryption.forgetSealedCopies(of: writes)
        return !writes.isEmpty
    }
}

nonisolated extension CreateMemoryPendingOperationHandler {
    func isDeleted(_ memoryID: UUID, owner: UUID, context: SyncContext) async throws -> Bool {
        let refresh = MemoryPendingOperationRefresh.self
        return try await refresh.unfinished(.hideMemory, owner: owner, in: context.pendingOperationStore)
            .contains { $0.requestData.flatMap(refresh.memoryID(in:)) == memoryID }
    }

    /// The last chance to keep a deleted memory on the phone. The deletion was saved and the app closed right
    /// after it, or an earlier version saved it. Those sent the memory first.
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        guard let memoryID = operation.requestData.flatMap(MemoryPendingOperationRefresh.memoryID(in:)),
              try await isDeleted(memoryID, owner: operation.ownerUserID, context: context) else { return false }
        return try await discard(memoryID, operation, context: context)
    }

    /// Whether the deleted memory is gone after a try that went wrong. A memory goes to the server when all of its
    /// files are there, in every version of the app. So while one is missing, the server can't have the memory.
    /// A file that the server had and deleted says nothing: the person can have taken the photo out of the memory on
    /// their iPad, or nothing used it for a week. The answers after a change of keys say nothing either. Then the
    /// deletion goes to the server, which knows.
    func discardsDeleted(
        _ memoryID: UUID, needing uploads: [MemoryQueuedUpload], with uploader: (any MemoryMediaUploading)?,
        _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> Bool {
        guard try await isDeleted(memoryID, owner: operation.ownerUserID, context: context) else { return false }
        do {
            guard try await !MemoryQueuedUploads.haveArrived(uploads, with: uploader) else { return false }
        } catch where MemoryRefusal(error) == .upload || error is RotationRequired
            || MemoryPendingOperationRefresh.isReplayOfRebasedWrite(error) {
            throw DeliveryUnconfirmed()
        }
        return try await discard(memoryID, operation, context: context, isKnownUnsent: true)
    }

    /// Whether the memory is gone because the person deleted it while its files went up. After an earlier try the
    /// partner can have it, and then it goes with its deletion behind it.
    func discardsDeletedInFirstTry(
        _ memoryID: UUID, _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> Bool {
        guard operation.isUntried,
              try await isDeleted(memoryID, owner: operation.ownerUserID, context: context) else { return false }
        return try await discard(memoryID, operation, context: context, isKnownUnsent: true)
    }

    private func discard(
        _ memoryID: UUID, _ operation: PendingSyncOperationSnapshot, context: SyncContext, isKnownUnsent: Bool = false
    ) async throws -> Bool {
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        return try await MemoryPendingOperationRefresh.discardUnsentMemory(
            memoryID, owner: operation.ownerUserID, memoryStore: memoryStore,
            pendingStore: context.pendingOperationStore, encryption: encryption, isKnownUnsent: isKnownUnsent
        )
    }
}

nonisolated extension HideMemoryPendingOperationHandler {
    /// The server has nothing to delete before the memory has gone, or this phone knows that it never will. So the
    /// memory gets its turn now, whatever delay an earlier failure gave it, and its files stop at once.
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        let (refresh, store) = (MemoryPendingOperationRefresh.self, context.pendingOperationStore)
        guard let memoryID = operation.requestData.flatMap(refresh.memoryID(in:)),
              let create = try await store.inFlightOperations(ownerUserID: operation.ownerUserID, kind: .createMemory)
                  .first(where: {
                      $0.requestData.flatMap(refresh.memoryID(in:)) == memoryID && $0.goes(before: operation)
                  }) else { return false }
        if let last = create.lastAttemptAt, last < operation.operation.localCreatedAt {
            try await store.endRetryDelay(clientOperationID: create.operation.id)
        }
        return true
    }
}

/// The end of a memory that the person deleted on this phone. When the partner deleted it instead
/// (`acceptRemoval`), what the person wrote and nobody could confirm stays for them to see.
extension MemoryPendingOperationRefresh {
    /// The server doesn't have the memory. Once nobody sends it any more, everything that the phone has of it
    /// goes. Returns false while the memory can still arrive, because the deletion has to come after it.
    nonisolated static func discardMissingMemory(
        _ memoryID: UUID, _ deletion: PendingSyncOperationSnapshot, gateway: any MemoryGateway,
        memoryStore: any MemoryRecordPersisting, context: SyncContext
    ) async throws -> Bool {
        let (owner, store) = (deletion.ownerUserID, context.pendingOperationStore)
        let creates = try await otherWrites(to: memoryID, than: deletion, in: store)
            .filter { $0.operationKind == .createMemory }
        guard creates.allSatisfy({ $0.status == .unconfirmed }) else { return false }
        let shown = try await memoryStore.load(ownerUserID: owner, memoryID: memoryID)?.snapshot.media ?? []
        try await takeBackPhotos(of: creates, and: shown, deletion, on: memoryID, gateway: gateway)

        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        // The writes go last, so a crash before that runs this again.
        try await memoryStore.remove(ownerUserID: owner, memoryID: memoryID)
        try await discard(
            otherWrites(to: memoryID, than: deletion, in: store), in: store, encryption: context.encryption
        )
        return true
    }

    /// The memory is gone on the server too. A write to it that stopped has nothing left to say, and would stay
    /// among the changes that nobody could confirm. One that is still in line hears it from the server.
    nonisolated static func discardStoppedWrites(
        to memoryID: UUID, _ deletion: PendingSyncOperationSnapshot, gateway: any MemoryGateway, context: SyncContext
    ) async throws {
        let store = context.pendingOperationStore
        let stopped = try await otherWrites(to: memoryID, than: deletion, in: store)
            .filter { $0.status == .unconfirmed || $0.status == .refused }
        let creates = stopped.filter { $0.operationKind == .createMemory }
        try await takeBackPhotos(of: creates, deletion, on: memoryID, gateway: gateway)
        try await discard(stopped, in: store, encryption: context.encryption)
    }

    /// A try whose answer was lost can have put the photos into another memory: the partner's of the same visit,
    /// or a second one of the same call. The server finds each photo by its own ID.
    private nonisolated static func takeBackPhotos(
        of creates: [PendingSyncOperationSnapshot], and shown: [MemoryMediaSnapshot] = [],
        _ deletion: PendingSyncOperationSnapshot, on memoryID: UUID, gateway: any MemoryGateway
    ) async throws {
        let sent = creates.compactMap { create in
            create.requestData.flatMap { try? JSONDecoder().decode(CreateMemoryOperationPayload.self, from: $0) }
        }.flatMap(\.optimisticMedia)
        for photo in Set((sent + shown).filter { $0.ownerUserID == deletion.ownerUserID }.map(\.memoryMediaID)) {
            do {
                _ = try await gateway.removeMemoryMedia(
                    RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: photo),
                    operation: VisitMemoryJoin.stableOperation("photo:\(photo)", after: deletion.operation, order: 0)
                )
            } catch where isMissingPhoto(error) {
                // Any other answer keeps the deletion, because nothing else remembers the photo.
                continue
            }
        }
    }

    /// Every write to the memory that is not over, also one that stopped.
    private nonisolated static func otherWrites(
        to memoryID: UUID, than deletion: PendingSyncOperationSnapshot, in store: any PendingSyncOperationPersisting
    ) async throws -> [PendingSyncOperationSnapshot] {
        var writes: [PendingSyncOperationSnapshot] = []
        for kind in memoryWriteKinds {
            writes += try await unfinished(kind, owner: deletion.ownerUserID, in: store).filter {
                $0.operation.id != deletion.operation.id && $0.requestData.flatMap(self.memoryID(in:)) == memoryID
            }
        }
        return writes
    }
}
