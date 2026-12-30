import Foundation

private nonisolated struct JoinedMemoryNotOnServerYet: Error {}

extension MemoryPendingOperationRefresh {
    nonisolated static func joined(
        _ create: PendingSyncOperationSnapshot,
        into joined: UUID,
        gateway: any MemoryGateway,
        memoryStore: any MemoryRecordPersisting,
        pendingStore: any PendingSyncOperationPersisting
    ) async throws {
        let owner = create.ownerUserID
        let sent = try JSONDecoder()
            .decodeQueuedPayload(CreateMemoryOperationPayload.self, from: create.requestData ?? Data())
        guard try await memoryStore.load(ownerUserID: owner, memoryID: sent.memoryID) != nil else {
            try await fail(writes(on: sent.memoryID, owner: owner, pendingStore: pendingStore), in: pendingStore)
            return
        }
        guard let row = try await serverRow(memoryID: joined, gateway: gateway) else {
            throw JoinedMemoryNotOnServerYet()
        }
        try verifyJoin(of: sent, into: row, owner: owner)
        await MemoryWriteLock.shared.take([sent.memoryID, joined])
        defer { MemoryWriteLock.shared.release([sent.memoryID, joined]) }
        let queued = try await writes(on: sent.memoryID, owner: owner, pendingStore: pendingStore)
        let previous = try await earlierRun(of: create, from: sent.memoryID, on: joined, pendingStore: pendingStore)
        var planned: Set<UUID> = []
        if let waiting = try await memoryStore.load(ownerUserID: owner, memoryID: sent.memoryID) {
            guard !waiting.snapshot.isUnavailable else { throw ContentProtectionError.missingKey }
            try await memoryStore.saveRemote([row], ownerUserID: owner, mergePolicy: .preserveLocalChanges)
            if row.isVisibleMemory {
                let adds = try await queuedAdds(on: sent.memoryID, owner: owner, pendingStore: pendingStore)
                let local = try await memoryStore.load(ownerUserID: owner, memoryID: joined)
                let plan = VisitMemoryJoin(
                    waitingCopy: waiting.snapshot, sentCreate: sent, joinedRow: row,
                    localJoinedNote: independentNote(local, excluding: previous),
                    descriptionEdits: descriptionEdits(in: queued), adds: adds,
                    sourceRevision: waiting.pendingOperationID ?? create.operation.id
                )
                planned = plan.operationIDs(after: create.operation)
                if waiting.snapshot.isVisible { planned.formUnion(movedAdds(in: previous, besides: adds)) }
                try await MemoryDataService(memoryStore: memoryStore, pendingOperationStore: pendingStore)
                    .queue(plan, on: joined, ownerUserID: owner, after: create.operation)
                if waiting.snapshot.isVisible {
                    try await moveComments(from: sent.memoryID, to: joined, owner: owner, pendingStore: pendingStore)
                }
            }
            if !waiting.snapshot.isVisible {
                try await endComments(on: sent.memoryID, movingTo: joined, after: create, pendingStore: pendingStore)
            }
        }
        try await retire(
            previous.filter { !planned.contains($0.operation.id) }, memoryStore: memoryStore, pendingStore: pendingStore
        )
        try await fail(queued, in: pendingStore)
        try await memoryStore.remove(ownerUserID: owner, memoryID: sent.memoryID)
    }

    /// What the person added to the waiting memory and that is not on its way to the joined one yet.
    private nonisolated static func queuedAdds(
        on memoryID: UUID, owner: UUID, pendingStore: any PendingSyncOperationPersisting
    ) async throws -> [VisitMemoryJoin.QueuedAdd] {
        try await unfinished(.attachMemoryMedia, owner: owner, in: pendingStore).compactMap { add in
            guard let payload = queuedAdd(add), payload.memoryID == memoryID else { return nil }
            return VisitMemoryJoin.QueuedAdd(operationID: add.operation.id, payload: payload)
        }
    }

    private nonisolated static func queuedAdd(
        _ write: PendingSyncOperationSnapshot
    ) -> AttachMemoryMediaOperationPayload? {
        guard write.operationKind == .attachMemoryMedia, let data = write.requestData else { return nil }
        return try? JSONDecoder().decode(AttachMemoryMediaOperationPayload.self, from: data)
    }

    /// The adds an earlier run of the join moved. An earlier version of the app queued them again without
    /// their pictures and kept the ones in `adds`, which then go instead.
    private nonisolated static func movedAdds(
        in previous: [PendingSyncOperationSnapshot], besides adds: [VisitMemoryJoin.QueuedAdd]
    ) -> Set<UUID> {
        let waiting = Set(adds.flatMap(\.payload.mediaAssetIDs))
        return Set(previous.filter { queuedAdd($0).map { waiting.isDisjoint(with: $0.mediaAssetIDs) } == true }
            .map(\.operation.id))
    }

    private nonisolated static func descriptionEdits(
        in queued: [PendingSyncOperationSnapshot]
    ) -> [MemoryPhotoDescription] {
        queued.filter { $0.operationKind == .updateMemory }.flatMap {
            (try? JSONDecoder().decode(UpdateMemoryOperationPayload.self, from: $0.requestData ?? Data()))?
                .photoDescriptions ?? []
        }
    }

    private nonisolated static func verifyJoin(
        of sent: CreateMemoryOperationPayload, into row: MemoryRemoteRow, owner: UUID
    ) throws {
        // A call back can belong to an adjacent call's memory. In that
        // case the owner's original photo links identify the joined row.
        let sameVisit = sent.visitID != nil && sent.visitID == row.visitID && sent.callID == nil
        let callPhoto = sent.callID != nil && sent.visitID == nil && row.memoryMediaStates.contains {
            $0.ownerUserID == owner && sent.mediaAssetIDs.contains($0.mediaAssetID)
        }
        guard row.coupleID == sent.coupleID, sameVisit || callPhoto else {
            throw ContentProtectionError.staleRevision
        }
    }

    /// A later drain can pick up a staged contribution while the interrupted source
    /// creation waits for a retry. Let that creation replan any changes first.
    nonisolated static func pendingJoin(
        from source: UUID?, operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSnapshot? {
        guard let source else { return nil }
        return try await context.pendingOperationStore.inFlightOperations(
            ownerUserID: operation.ownerUserID, kind: .createMemory
        ).first { $0.requestData.flatMap(memoryID(in:)) == source }
    }

    private nonisolated static func independentNote(
        _ local: MemoryRecord?, excluding earlier: [PendingSyncOperationSnapshot]
    ) -> String? {
        guard let local, let note = local.snapshot.ownNote?.visibleBody else { return nil }
        guard earlier.contains(where: { $0.operation.id == local.pendingOperationID }) else { return note }
        // The local merge policy can keep our own queued contribution on disk after a crash.
        for item in earlier where item.operationKind == .upsertMemoryNote {
            if let data = item.requestData,
               let payload = try? JSONDecoder().decode(UpsertMemoryNoteOperationPayload.self, from: data),
               payload.body == note { return nil }
        }
        return note
    }

    /// Include a separate memory prepared before interruption, even though it has a different ID.
    private nonisolated static func earlierRun(
        of create: PendingSyncOperationSnapshot, from source: UUID, on joined: UUID,
        pendingStore: any PendingSyncOperationPersisting
    ) async throws -> [PendingSyncOperationSnapshot] {
        let owner = create.ownerUserID
        var previous = try await writes(on: joined, owner: owner, pendingStore: pendingStore)
        previous += try await pendingStore.inFlightOperations(ownerUserID: owner, kind: .createMemory).filter {
            guard let data = $0.requestData, $0.operation.id != create.operation.id,
                  let payload = try? JSONDecoder().decodeQueuedPayload(CreateMemoryOperationPayload.self, from: data)
            else { return false }
            return payload.joinedFrom == source && payload.memoryID != joined && payload.memoryID != source
        }
        return previous.filter {
            $0.operation.clientID == create.operation.clientID &&
                $0.operation.clientSequence == create.operation.clientSequence
        }
    }

    private nonisolated static func retire(
        _ previous: [PendingSyncOperationSnapshot], memoryStore: any MemoryRecordPersisting,
        pendingStore: any PendingSyncOperationPersisting
    ) async throws {
        for item in previous {
            if item.operationKind == .createMemory, let id = item.requestData.flatMap(memoryID(in:)) {
                let owner = item.ownerUserID
                await MemoryWriteLock.shared.take([id])
                defer { MemoryWriteLock.shared.release([id]) }
                // Never remove a separate copy the owner has since edited independently.
                if let record = try await memoryStore.load(ownerUserID: owner, memoryID: id) {
                    guard record.pendingOperationID == item.operation.id,
                          try await !hasOtherWrites(to: id, than: item, in: pendingStore) else { continue }
                    try await memoryStore.remove(ownerUserID: owner, memoryID: id)
                }
                try await fail([item], in: pendingStore)
            } else {
                try await fail([item], in: pendingStore)
            }
        }
    }

    private nonisolated static func writes(
        on memoryID: UUID,
        owner: UUID,
        pendingStore: any PendingSyncOperationPersisting
    ) async throws -> [PendingSyncOperationSnapshot] {
        var queued: [PendingSyncOperationSnapshot] = []
        for kind in memoryWriteKinds where kind != .createMemory {
            queued += try await pendingStore.inFlightOperations(ownerUserID: owner, kind: kind)
                .filter { $0.requestData.flatMap(memoryID(in:)) == memoryID }
        }
        return queued
    }

    private nonisolated static func fail(
        _ writes: [PendingSyncOperationSnapshot],
        in pendingStore: any PendingSyncOperationPersisting
    ) async throws {
        for write in writes {
            try await pendingStore.markTerminalFailure(
                clientOperationID: write.operation.id,
                errorDescription: joinedReason,
                at: Date()
            )
        }
    }
}
