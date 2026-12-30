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
              try await isDeleted(memoryID, owner: operation.ownerUserID, context: context) else {
            return try await waitsForAnotherDeletion(operation, context: context)
        }
        return try await discard(memoryID, operation, context: context)
    }

    /// The server puts a new memory of a visit or a call into the one it has. When the person has just deleted that
    /// one, the new one waits, or it would go with it. It goes when the server has refused the deletion a few times
    /// (`goes(before:)` has the same limit), or after a day. A memory that is deleted itself never waits here, so two
    /// can't wait for each other.
    private func waitsForAnotherDeletion(
        _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> Bool {
        let (refresh, owner) = (MemoryPendingOperationRefresh.self, operation.ownerUserID)
        let store = context.pendingOperationStore
        let payload = { (create: PendingSyncOperationSnapshot) in
            create.requestData.flatMap { try? JSONDecoder().decode(CreateMemoryOperationPayload.self, from: $0) }
        }
        let mayNeverGo = { (write: PendingSyncOperationSnapshot?) in
            write.map { $0.lastFailureKind == .other && $0.attemptCount >= 3 } ?? false
        }
        guard let new = payload(operation), new.joinedFrom == nil else { return false }
        let creates = try await store.inFlightOperations(ownerUserID: owner, kind: .createMemory)
        for deletion in try await store.inFlightOperations(ownerUserID: owner, kind: .hideMemory)
        where abs(deletion.operation.localCreatedAt.timeIntervalSinceNow) < 86_400 {
            guard let id = deletion.requestData.flatMap(refresh.memoryID(in:)) else { continue }
            let create = creates.first { $0.requestData.flatMap(refresh.memoryID(in:)) == id }
            let (old, known) = (create.flatMap(payload), try await memoryStore.load(ownerUserID: owner, memoryID: id))
            guard !mayNeverGo(deletion), !mayNeverGo(create), old?.joinedFrom == nil else { continue }
            if let visitID = new.visitID, visitID == old?.visitID ?? known?.snapshot.visitID { return true }
            // Calls soon after each other share a memory.
            if let callID = new.callID, old?.callID != nil || known?.snapshot.call != nil
                || id == MemoriesViewModel.callMemoryID(callID) { return true }
        }
        return false
    }

    /// Whether the memory is over because the person deleted it, also while its files went up. Once a try may have
    /// reached the server, the memory first uses up its operation ID, like a message does (`ThreadChatWithdrawal`):
    /// - The server never had it. Now it refuses the ID, so a try that arrives late makes nothing, and nothing of the
    ///   memory goes there. The server clears the files that did, because nothing uses them.
    /// - The server has it, and refuses the ID here. The receipt says where the photos are, and the deletion that
    ///   waits in the queue takes the memory away.
    func discardsDeleted(
        _ memoryID: UUID, _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> Bool {
        let (refresh, store) = (MemoryPendingOperationRefresh.self, context.pendingOperationStore)
        let deletions = try await refresh.unfinished(.hideMemory, owner: operation.ownerUserID, in: store)
            .filter { $0.requestData.flatMap(refresh.memoryID(in:)) == memoryID }
        guard !deletions.isEmpty else { return false }
        guard !operation.isUntried else {
            return try await discard(memoryID, operation, context: context, isKnownUnsent: true)
        }
        // The server remembers an ID for 30 days. After that the deletion asks it about the memory itself.
        guard !operation.operation.outsideReceiptWindow else { throw DeliveryUnconfirmed() }
        var taken: PaeoniaConvexError?
        do {
            try await gateway.useUp(operation.operation)
        } catch let error as PaeoniaConvexError where error == .operationTaken {
            taken = error
        }
        // Builds up to 1.1 let the deletion fail while its memory was in line.
        for deletion in deletions { try await store.endRetryDelay(clientOperationID: deletion.operation.id) }
        if let taken { throw EarlierRequestTaken(mismatch: taken) }
        guard try await discard(memoryID, operation, context: context, isKnownUnsent: true) else {
            throw DeliveryUnconfirmed()
        }
        return true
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
    /// The server has nothing to delete before this phone knows whether the memory got there. So the memory gets its
    /// turn now, whatever an earlier failure said, and its files stop at once.
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        let (refresh, store) = (MemoryPendingOperationRefresh.self, context.pendingOperationStore)
        guard let memoryID = operation.requestData.flatMap(refresh.memoryID(in:)),
              let create = try await store.inFlightOperations(ownerUserID: operation.ownerUserID, kind: .createMemory)
                  .first(where: { $0.requestData.flatMap(refresh.memoryID(in:)) == memoryID }) else { return false }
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
