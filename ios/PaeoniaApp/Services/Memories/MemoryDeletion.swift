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
    /// The person deleted a new memory that this phone has not tried to send yet. Nobody else has seen it, so
    /// nothing of it goes to the server. Returns false for any other memory, which goes there with its deletion
    /// behind it.
    nonisolated static func discardUnsentMemory(
        _ memoryID: UUID, owner: UUID, memoryStore: any MemoryRecordPersisting,
        pendingStore: any PendingSyncOperationPersisting, encryption: PaeoniaEncryption
    ) async throws -> Bool {
        let writes = try await memoryStore.removeUnsent(ownerUserID: owner, memoryID: memoryID, from: pendingStore)
        // If the app closes before this, `OutgoingMediaSweep` deletes the files.
        MemoryQueuedUploads.deleteFiles(of: writes.flatMap(MemoryQueuedUploads.uploads(in:)))
        encryption.forgetSealedCopies(of: writes)
        return !writes.isEmpty
    }
}

nonisolated extension CreateMemoryPendingOperationHandler {
    /// The last chance to keep a deleted memory on the phone. The deletion was saved and the app closed right
    /// after it, or an earlier version saved it. Those sent the memory first.
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        let (refresh, owner) = (MemoryPendingOperationRefresh.self, operation.ownerUserID)
        let store = context.pendingOperationStore
        guard let memoryID = operation.requestData.flatMap(refresh.memoryID(in:)),
              try await refresh.unfinished(.hideMemory, owner: owner, in: store).contains(where: {
                  $0.requestData.flatMap(refresh.memoryID(in:)) == memoryID
              }) else { return false }
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        return try await refresh.discardUnsentMemory(
            memoryID, owner: owner, memoryStore: memoryStore, pendingStore: store, encryption: encryption
        )
    }
}

nonisolated extension HideMemoryPendingOperationHandler {
    /// The person deleted the new memory at the moment its send started. While only its files are on their way,
    /// nobody has seen it, so neither of them goes. If an earlier try may have arrived, the deletion comes after it.
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        let (refresh, owner) = (MemoryPendingOperationRefresh.self, operation.ownerUserID)
        let store = context.pendingOperationStore
        func isSendingFiles(_ memoryID: UUID) async throws -> Bool {
            try await store.inFlightOperations(ownerUserID: owner, kind: .createMemory).contains {
                $0.lastFailureKind == .uploading && $0.requestData.flatMap(refresh.memoryID(in:)) == memoryID
            }
        }
        guard let memoryID = operation.requestData.flatMap(refresh.memoryID(in:)),
              try await isSendingFiles(memoryID) else { return false }
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        guard try await refresh.discardUnsentMemory(
            memoryID, owner: owner, memoryStore: memoryStore, pendingStore: store, encryption: context.encryption
        ) else { return try await isSendingFiles(memoryID) }
        // The deletion of a call's memory still goes.
        return try await !store.inFlightOperations(ownerUserID: owner, kind: .hideMemory)
            .contains { $0.operation.id == operation.operation.id }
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
