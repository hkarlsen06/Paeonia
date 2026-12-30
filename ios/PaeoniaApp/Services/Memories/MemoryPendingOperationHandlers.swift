import Foundation

// Every handler ends a queued memory write in one of four ways:
// - The server accepted it: pull the server copy so the local record is clean again.
// - The partner changed the memory first (revision conflict): rebase the write on the
//   server copy and send it again, keeping the partner's change for anything this
//   write didn't touch.
// - The server refused it because the memory is gone (the partner deleted it): show
//   the server copy on this device and stop retrying.
// - The server will never take it as it is (`MemoryRefusal`, such as too many photos):
//   stop retrying and show the memory as not sent, so newer edits are not held up.
// Any other failure is thrown, so the outbox retries later. Nothing is marked as a
// conflict, because a conflicted record would never take server updates again.

nonisolated struct CreateMemoryPendingOperationHandler: MemoryUploadHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .createMemory

    private let gateway: any MemoryGateway
    let memoryStore: any MemoryRecordPersisting
    private let uploader: (any MemoryMediaUploading)?
    let imageCache: any MemoryMediaImageCacheWriting
    let encryption: PaeoniaEncryption

    init(
        gateway: any MemoryGateway, memoryStore: any MemoryRecordPersisting,
        uploader: (any MemoryMediaUploading)? = nil,
        imageCache: any MemoryMediaImageCacheWriting = MemoryMediaImageDiskCache(),
        encryption: PaeoniaEncryption = .shared
    ) {
        self.gateway = gateway
        self.memoryStore = memoryStore
        self.uploader = uploader
        self.imageCache = imageCache
        self.encryption = encryption
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let requestData = operation.requestData else {
            return .terminalFailure("Missing create memory payload")
        }

        let payload = try JSONDecoder().decodeQueuedPayload(CreateMemoryOperationPayload.self, from: requestData)
        if let source = try await MemoryPendingOperationRefresh.pendingJoin(
            from: payload.joinedFrom, operation: operation, context: context
        ) {
            return .retry(after: MemoryPendingOperationRefresh.retryDate(after: source))
        }
        try await memoryStore.requireAvailable(payload.memoryID, for: operation)
        let refresh = MemoryPendingOperationRefresh.self
        let pendingStore = context.pendingOperationStore
        var kept = payload.without()
        let storedID: UUID
        do {
            guard try await sendFiles(of: kept, operation, context: context) else { return .succeeded }
            // An upload can take minutes, and the person may have removed a photo meanwhile.
            kept = kept.without(try await refresh.removedPhotoIDs(operation.ownerUserID, in: pendingStore))
            // The server refuses an empty memory, and a photo the person removed is never sent.
            guard !kept.isEmpty else { throw MemoryRefusal.check }
            storedID = try await create(kept, queued: payload, operation)
        } catch is MemoryFileDidNotArrive {
            return try await refresh.refuseNewMemory(payload.memoryID, .check, operation, context: context)
        } catch {
            guard let refusal = MemoryRefusal(error) else { throw error }
            // An earlier try whose answer was lost can have made the memory. Both partners' phones pick the
            // same id for the memory of a call, so there it proves nothing, unless nothing is left to add.
            guard payload.callID == nil || kept.isEmpty,
                  try await refresh.serverRow(memoryID: payload.memoryID, gateway: gateway) != nil else {
                if try await goesAgain(after: refusal, operation, context: context) { return .retry(after: Date()) }
                return try await refresh.refuseNewMemory(payload.memoryID, refusal, operation, context: context)
            }
            storedID = payload.memoryID
        }
        return try await reconcile(
            OperationAcknowledgment(committed: true, memoryID: storedID), for: operation, context: context
        )
    }

    /// False when the person deleted the memory and nothing of it has to go, also when they did it during the upload.
    private func sendFiles(
        of memory: CreateMemoryOperationPayload, _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> Bool {
        let refresh = MemoryPendingOperationRefresh.self
        let removed = try await refresh.removedPhotoIDs(operation.ownerUserID, in: context.pendingOperationStore)
        if try await discardsDeleted(
            memory.memoryID, needing: memory.without(removed).uploads, with: uploader, operation, context: context
        ) { return false }
        try await refresh.send(memory.uploads, with: uploader, for: operation, context: context)
        return try await !discardsDeletedInFirstTry(memory.memoryID, operation, context: context)
    }

    /// Whether the refused memory goes again under a new ID, with new uploads or with what the person added
    /// after they removed every photo.
    private func goesAgain(
        after refusal: MemoryRefusal, _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> Bool {
        if refusal == .upload, try await renewsUploads(operation, context: context) { return true }
        return try await dataService(in: context).refill(operation)
    }

    /// Sends the memory as `kept`. A mismatch means an earlier try, whose answer was lost, already
    /// made the memory with a photo the person removed since. Repeating that request returns the
    /// memory's id. When the phone can't repeat it, only the receipt says which memory the photos are in.
    private func create(
        _ kept: CreateMemoryOperationPayload, queued: CreateMemoryOperationPayload,
        _ operation: PendingSyncOperationSnapshot
    ) async throws -> UUID {
        let refresh = MemoryPendingOperationRefresh.self
        do {
            return try await gateway.createMemory(kept, operation: operation.operation)
        } catch where refresh.isReplayOfRebasedWrite(error) {
            do {
                return try await gateway.createMemory(queued, operation: operation.operation)
            } catch where refresh.isReplayOfRebasedWrite(error) {
                // The earlier try had left out some removed photos, but not all of them.
                guard let row = try await refresh.serverRow(memoryID: queued.memoryID, gateway: gateway),
                      row.isVisibleMemory else { throw EarlierRequestTaken(mismatch: error) }
                return queued.memoryID
            }
        }
    }

    func reconcile(
        _ receipt: OperationAcknowledgment, for operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard receipt.committed, let data = operation.requestData,
              (receipt.unavailable == true) != (receipt.memoryID != nil) else {
            throw ContentProtectionError.staleRevision
        }
        let payload = try JSONDecoder().decodeQueuedPayload(CreateMemoryOperationPayload.self, from: data)
        let original = payload.memoryID
        if receipt.unavailable == true {
            try await discardRemovedCreate(operation, payload: payload, context: context)
            return .succeeded
        }
        if let storedID = receipt.memoryID, storedID != original {
            guard payload.joinedFrom == nil, payload.visitID != nil || payload.callID != nil else {
                throw ContentProtectionError.staleRevision
            }
            try await MemoryPendingOperationRefresh.joined(
                operation,
                into: storedID,
                gateway: gateway,
                memoryStore: memoryStore,
                pendingStore: context.pendingOperationStore
            )
        }
        return try await MemoryPendingOperationRefresh.succeeded(
            operation,
            gateway: gateway,
            memoryStore: memoryStore,
            context: context
        )
    }

    /// Only remove the optimistic copy of this particular creation. A
    /// subsequent user edit or delete still has its own outbox entry.
    private func discardRemovedCreate(
        _ operation: PendingSyncOperationSnapshot, payload: CreateMemoryOperationPayload, context: SyncContext
    ) async throws {
        let id = payload.memoryID
        let owner = operation.ownerUserID
        await MemoryWriteLock.shared.take([id])
        defer { MemoryWriteLock.shared.release([id]) }
        guard let current = try await memoryStore.load(ownerUserID: owner, memoryID: id),
              current.snapshot.coupleID == payload.coupleID, current.pendingOperationID == operation.operation.id,
              try await !MemoryPendingOperationRefresh.hasOtherWrites(
                  to: id, than: operation, in: context.pendingOperationStore
              ) else { return }
        try await memoryStore.remove(ownerUserID: owner, memoryID: id)
    }
}

nonisolated struct UpdateMemoryPendingOperationHandler: MemoryChangeHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .updateMemory

    private let gateway: any MemoryGateway
    private let memoryStore: any MemoryRecordPersisting

    init(gateway: any MemoryGateway, memoryStore: any MemoryRecordPersisting) {
        self.gateway = gateway
        self.memoryStore = memoryStore
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let requestData = operation.requestData else {
            return .terminalFailure("Missing update memory payload")
        }

        let payload = try JSONDecoder().decodeQueuedPayload(UpdateMemoryOperationPayload.self, from: requestData)
        try await memoryStore.requireAvailable(payload.memoryID, for: operation)
        let refresh = MemoryPendingOperationRefresh.self
        if let older = try await refresh.olderPendingWrite(
            before: operation,
            memoryID: payload.memoryID,
            context: context,
            memoryIDIn: { try? JSONDecoder().decode(UpdateMemoryOperationPayload.self, from: $0).memoryID }
        ) {
            return .retry(after: refresh.retryDate(after: older))
        }

        do {
            _ = try await gateway.updateMemory(payload, operation: operation.operation)
        } catch where refresh.isMemoryConflict(error) {
            guard let row = try await refresh.serverRow(memoryID: payload.memoryID, gateway: gateway) else {
                throw error
            }
            guard row.isVisibleMemory else {
                return try await refresh.acceptRemoval(row, operation, memoryStore: memoryStore, context: context)
            }
            return try await resend(payload, onto: row, operation, context: context)
        } catch {
            return try await settleRefused(error, payload, operation, context: context)
        }

        return try await refresh.succeeded(operation, gateway: gateway, memoryStore: memoryStore, context: context)
    }

    /// When the server refuses an edit because it describes a photo the memory does not have, sends
    /// the edit again without those descriptions. Any other refusal settles as before.
    private func settleRefused(
        _ error: any Error,
        _ payload: UpdateMemoryOperationPayload,
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        let refresh = MemoryPendingOperationRefresh.self
        if refresh.isServerRejection(error), !refresh.isReplayOfRebasedWrite(error), !payload.photoDescriptions.isEmpty,
           let row = try await refresh.serverRow(memoryID: payload.memoryID, gateway: gateway), row.isVisibleMemory,
           try await describable(payload.photoDescriptions, on: row, operation, context: context).count
            < payload.photoDescriptions.count {
            return try await resend(payload, onto: row, operation, context: context)
        }
        return try await refresh.settleRejectedWrite(
            error, memoryID: payload.memoryID, operation, gateway: gateway, memoryStore: memoryStore, context: context
        )
    }

    /// Sends the edit again on top of the server's `row`, when anything is left to change. With the partner's
    /// newer title it goes back in line under an ID of its own, because the encryption never seals two titles
    /// for one ID.
    private func resend(
        _ payload: UpdateMemoryOperationPayload,
        onto row: MemoryRemoteRow,
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        let rebased = payload.rebased(onto: row)
        let descriptions = try await describable(rebased.photoDescriptions, on: row, operation, context: context)
        if rebased.title != row.title || rebased.memoryDate != row.memoryDate || !descriptions.isEmpty {
            let edit = rebased.describing(descriptions)
            guard edit.title == payload.title else {
                try await MemoryDataService(
                    memoryStore: memoryStore, pendingOperationStore: context.pendingOperationStore,
                    encryption: context.encryption
                ).replace(operation, with: edit)
                return .retry(after: Date())
            }
            _ = try await gateway.updateMemory(edit, operation: operation.operation)
        }
        return try await MemoryPendingOperationRefresh.succeeded(
            operation, gateway: gateway, memoryStore: memoryStore, context: context
        )
    }
}

nonisolated struct SetMemoryPlacePendingOperationHandler: MemoryChangeHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .setMemoryPlace

    private let gateway: any MemoryGateway
    private let memoryStore: any MemoryRecordPersisting

    init(gateway: any MemoryGateway, memoryStore: any MemoryRecordPersisting) {
        self.gateway = gateway
        self.memoryStore = memoryStore
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let requestData = operation.requestData else {
            return .terminalFailure("Missing set memory place payload")
        }

        let payload = try JSONDecoder().decodeQueuedPayload(SetMemoryPlaceOperationPayload.self, from: requestData)
        try await memoryStore.requireAvailable(payload.memoryID, for: operation)
        let refresh = MemoryPendingOperationRefresh.self
        // The server keeps the last place it receives, so an older place still waiting
        // to retry must land first.
        if let older = try await refresh.olderPendingWrite(
            before: operation,
            memoryID: payload.memoryID,
            context: context,
            memoryIDIn: { try? JSONDecoder().decode(SetMemoryPlaceOperationPayload.self, from: $0).memoryID }
        ) {
            return .retry(after: refresh.retryDate(after: older))
        }

        do {
            _ = try await gateway.setMemoryPlace(payload, operation: operation.operation)
        } catch {
            return try await refresh.settleRejectedWrite(
                error,
                memoryID: payload.memoryID,
                operation,
                gateway: gateway,
                memoryStore: memoryStore,
                context: context
            )
        }
        return try await refresh.succeeded(operation, gateway: gateway, memoryStore: memoryStore, context: context)
    }
}

nonisolated struct HideMemoryPendingOperationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .hideMemory

    let gateway: any MemoryGateway
    let memoryStore: any MemoryRecordPersisting

    init(gateway: any MemoryGateway, memoryStore: any MemoryRecordPersisting) {
        self.gateway = gateway
        self.memoryStore = memoryStore
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let requestData = operation.requestData else {
            return .terminalFailure("Missing hide memory payload")
        }

        let payload = try JSONDecoder().decodeQueuedPayload(HideMemoryOperationPayload.self, from: requestData)
        try await memoryStore.requireAvailable(payload.memoryID, for: operation)
        let refresh = MemoryPendingOperationRefresh.self
        if try await refresh.discardRefusedMemory(
            payload.memoryID, owner: operation.ownerUserID, memoryStore: memoryStore, context: context
        ) { return .succeeded }

        do {
            _ = try await gateway.hideMemory(payload, operation: operation.operation)
        } catch {
            if try await settleRefused(error, payload, operation, context: context) { return .succeeded }
        }
        let result = try await refresh.succeeded(
            operation, gateway: gateway, memoryStore: memoryStore, context: context
        )
        try await refresh.discardStoppedWrites(to: payload.memoryID, operation, gateway: gateway, context: context)
        return result
    }
}

nonisolated struct AttachMemoryMediaPendingOperationHandler: MemoryChangeHandling, MemoryUploadHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .attachMemoryMedia

    private let gateway: any MemoryGateway
    let memoryStore: any MemoryRecordPersisting
    private let uploader: (any MemoryMediaUploading)?
    let imageCache: any MemoryMediaImageCacheWriting
    let encryption: PaeoniaEncryption

    init(
        gateway: any MemoryGateway, memoryStore: any MemoryRecordPersisting,
        uploader: (any MemoryMediaUploading)? = nil,
        imageCache: any MemoryMediaImageCacheWriting = MemoryMediaImageDiskCache(),
        encryption: PaeoniaEncryption = .shared
    ) {
        self.gateway = gateway
        self.memoryStore = memoryStore
        self.uploader = uploader
        self.imageCache = imageCache
        self.encryption = encryption
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let requestData = operation.requestData else {
            return .terminalFailure("Missing attach memory media payload")
        }

        let refresh = MemoryPendingOperationRefresh.self
        let (owner, pendingStore) = (operation.ownerUserID, context.pendingOperationStore)
        var payload = try JSONDecoder()
            .decodeQueuedPayload(AttachMemoryMediaOperationPayload.self, from: requestData).without()
        try await memoryStore.requireAvailable(payload.memoryID, for: operation)
        guard try await !isDeleted(payload.memoryID, owner: owner, context: context) else {
            return .terminalFailure("Memory no longer exists")
        }
        do {
            try await refresh.send(payload.uploads, with: uploader, for: operation, context: context)
            // An upload can take minutes, and the person may have removed a photo meanwhile.
            payload = payload.without(try await refresh.removedPhotoIDs(owner, in: pendingStore))
            guard !payload.optimisticMedia.isEmpty else { return .succeeded }
            _ = try await gateway.attachMemoryMedia(payload, operation: operation.operation)
        } catch {
            // The person may have removed the photos while they went up.
            payload = payload.without(try await refresh.removedPhotoIDs(owner, in: pendingStore))
            guard !payload.optimisticMedia.isEmpty else { return .succeeded }
            if error is MemoryFileDidNotArrive { return .refused(MemoryRefusal.check.rawValue) }
            // An earlier try whose answer was lost can have added the photos.
            let photoIDs = Set(payload.optimisticMedia.map(\.memoryMediaID))
            let isUploadRefused = MemoryRefusal(error) == .upload
            if isUploadRefused, let row = try await refresh.serverRow(memoryID: payload.memoryID, gateway: gateway),
               photoIDs.isSubset(of: row.memoryMediaIDs) {
                return try await refresh.succeeded(
                    operation, gateway: gateway, memoryStore: memoryStore, context: context
                )
            }
            let result = try await refresh.settleRejectedWrite(
                error, memoryID: payload.memoryID, operation, gateway: gateway, memoryStore: memoryStore,
                context: context
            )
            guard isUploadRefused, case .refused = result, try await renewsUploads(operation, context: context)
            else { return result }
            return .retry(after: Date())
        }
        return try await refresh.succeeded(operation, gateway: gateway, memoryStore: memoryStore, context: context)
    }
}

/// A removal waits for the first try of the write that sends the photo, and never for a new memory the
/// server refused. A try whose answer was lost can have put the photo into the partner's memory of the same
/// visit, and the partner sees it there however long that write waits. The server finds the photo by its own
/// ID, so the removal also goes when this phone can't open the memory, such as after a lost key.
nonisolated struct RemoveMemoryMediaPendingOperationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .removeMemoryMedia

    private let gateway: any MemoryGateway
    private let memoryStore: any MemoryRecordPersisting

    init(gateway: any MemoryGateway, memoryStore: any MemoryRecordPersisting) {
        self.gateway = gateway
        self.memoryStore = memoryStore
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let requestData = operation.requestData else {
            return .terminalFailure("Missing remove memory media payload")
        }

        let payload = try JSONDecoder().decodeQueuedPayload(RemoveMemoryMediaOperationPayload.self, from: requestData)
        let refresh = MemoryPendingOperationRefresh.self
        let adding = try await refresh.pendingAdd(of: payload.memoryMediaID, operation, context: context)
        // The server doesn't have the photo yet, so it would refuse this, and the photo would arrive later.
        if let adding, !adding.hasBeenAttempted { return .retry(after: refresh.retryDate(after: adding)) }
        do {
            _ = try await gateway.removeMemoryMedia(payload, operation: operation.operation)
        } catch {
            // The photo isn't there, and a try that is still on its way could bring it.
            if let adding, refresh.isServerRejection(error) { return .retry(after: adding.nextRetryAt) }
            guard try await isGone(payload, error) else {
                return try await refresh.settleRejectedWrite(
                    error, memoryID: payload.memoryID, operation, gateway: gateway, memoryStore: memoryStore,
                    context: context
                )
            }
        }
        // Before the removal leaves the queue, so there is always something that remembers it.
        try await MemoryDataService(
            memoryStore: memoryStore, pendingOperationStore: context.pendingOperationStore,
            encryption: context.encryption
        ).finishRemoval(payload, ownerUserID: operation.ownerUserID)
        return try await refresh.succeeded(operation, gateway: gateway, memoryStore: memoryStore, context: context)
    }

    /// A photo that is already gone (never sent, removed on another device, or by moderation) needs no more
    /// work on the server.
    private func isGone(_ payload: RemoveMemoryMediaOperationPayload, _ error: any Error) async throws -> Bool {
        let refresh = MemoryPendingOperationRefresh.self
        guard refresh.isServerRejection(error) else { return false }
        guard let row = try await refresh.serverRow(memoryID: payload.memoryID, gateway: gateway) else {
            // The server never made the memory. It looked for the photo in every other one too.
            return refresh.isMissingPhoto(error)
        }
        return row.isVisibleMemory && !row.memoryMediaIDs.contains(payload.memoryMediaID)
    }
}
