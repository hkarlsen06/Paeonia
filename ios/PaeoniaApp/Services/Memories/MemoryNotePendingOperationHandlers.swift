import Foundation

nonisolated struct UpsertMemoryNotePendingOperationHandler: MemoryChangeHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .upsertMemoryNote

    private static func canAppend(
        _ body: String, _ writing: CreateMemoryOperationPayload, to row: MemoryRemoteRow
    ) -> Bool {
        guard writing.visitID == nil, let current = row.ownNoteBody, let added = writing.noteBody else {
            return false
        }
        return body == "\(current)\n\n\(added)"
    }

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
            return .terminalFailure("Missing upsert memory note payload")
        }

        let payload = try JSONDecoder().decodeQueuedPayload(UpsertMemoryNoteOperationPayload.self, from: requestData)
        try await memoryStore.requireAvailable(payload.memoryID, for: operation)
        let refresh = MemoryPendingOperationRefresh.self
        if let source = try await refresh.pendingJoin(
            from: payload.joinedWriting?.joinedFrom, operation: operation, context: context
        ) {
            return .retry(after: refresh.retryDate(after: source))
        }
        if let older = try await refresh.olderPendingWrite(
            before: operation,
            memoryID: payload.memoryID,
            context: context,
            memoryIDIn: { try? JSONDecoder().decode(UpsertMemoryNoteOperationPayload.self, from: $0).memoryID }
        ) {
            return .retry(after: refresh.retryDate(after: older))
        }

        do {
            _ = try await gateway.upsertMemoryNote(payload, operation: operation.operation)
        } catch where refresh.isMemoryConflict(error) {
            guard let row = try await refresh.serverRow(memoryID: payload.memoryID, gateway: gateway) else {
                throw error
            }
            guard row.isVisibleMemory else {
                return try await refresh.acceptRemoval(row, operation, memoryStore: memoryStore, context: context)
            }
            try await reconcile(payload, on: row, operation: operation, context: context)
        } catch {
            return try await refresh.settleRejectedWrite(
                error, memoryID: payload.memoryID, operation,
                gateway: gateway, memoryStore: memoryStore, context: context
            )
        }

        return try await refresh.succeeded(operation, gateway: gateway, memoryStore: memoryStore, context: context)
    }

    /// Keep a note written on another device during a join. Only rebase a call
    /// contribution when the combined text still includes the whole latest note.
    private func reconcile(
        _ payload: UpsertMemoryNoteOperationPayload,
        on row: MemoryRemoteRow,
        operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws {
        if let writing = payload.joinedWriting, !Self.canAppend(payload.body, writing, to: row) {
            if row.ownNoteBody != payload.body {
                let recovery = VisitMemoryJoin.stableOperation("separate", after: operation.operation, order: 0)
                try await MemoryDataService(
                    memoryStore: memoryStore, pendingOperationStore: context.pendingOperationStore
                )
                    .queueCreation(writing, ownerUserID: operation.ownerUserID, operation: recovery)
            }
            return
        }
        _ = try await gateway.upsertMemoryNote(
            UpsertMemoryNoteOperationPayload(
                memoryID: payload.memoryID,
                expectedRevision: row.ownNoteRevision,
                body: payload.body
            ),
            operation: operation.operation
        )
    }
}

nonisolated struct DeleteMemoryNotePendingOperationHandler: MemoryChangeHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .deleteMemoryNote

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
            return .terminalFailure("Missing delete memory note payload")
        }
        let payload = try JSONDecoder().decodeQueuedPayload(DeleteMemoryNoteOperationPayload.self, from: requestData)
        try await memoryStore.requireAvailable(payload.memoryID, for: operation)
        let refresh = MemoryPendingOperationRefresh.self
        // The note that a join brings can still wait for its next try, and would arrive after this.
        if let note = try await refresh.olderPendingWrite(
            before: operation, of: .upsertMemoryNote, memoryID: payload.memoryID, context: context,
            memoryIDIn: refresh.memoryID(in:)
        ) {
            return .retry(after: refresh.retryDate(after: note))
        }
        // That note can also have arrived after the person deleted it, and then its write stopped here.
        let stopped = try await refresh.unfinished(
            .upsertMemoryNote, owner: operation.ownerUserID, in: context.pendingOperationStore
        ).filter { $0.isOlder(than: operation) && $0.requestData.flatMap(refresh.memoryID(in:)) == payload.memoryID }
        if try await hasNewerNote(than: operation, on: payload.memoryID, besides: stopped) {
            return try await refresh.succeeded(operation, gateway: gateway, memoryStore: memoryStore, context: context)
        }
        do {
            try await gateway.deleteMemoryNote(payload, operation: operation.operation)
        } catch where refresh.isMemoryConflict(error) {
            // A note that changed since the delete is kept.
            return try await refresh.succeeded(operation, gateway: gateway, memoryStore: memoryStore, context: context)
        } catch {
            return try await refresh.settleRejectedWrite(
                error, memoryID: payload.memoryID, operation,
                gateway: gateway, memoryStore: memoryStore, context: context
            )
        }
        try await refresh.discard(stopped, in: context.pendingOperationStore, encryption: context.encryption)
        return try await refresh.succeeded(operation, gateway: gateway, memoryStore: memoryStore, context: context)
    }

    /// The first try of an old deletion can have got through, and then the note on the server is one that the
    /// person wrote later, on another device. It starts at the first revision too, so only its age tells.
    private func hasNewerNote(
        than deletion: PendingSyncOperationSnapshot, on memoryID: UUID, besides stopped: [PendingSyncOperationSnapshot]
    ) async throws -> Bool {
        guard deletion.hasBeenAttempted, deletion.operation.outsideReceiptWindow,
              let row = try await MemoryPendingOperationRefresh.serverRow(memoryID: memoryID, gateway: gateway),
              let written = row.ownNoteUpdatedAt else { return false }
        return written > deletion.operation.localCreatedAt && !stopped.contains { write in
            let note = write.requestData.flatMap {
                try? JSONDecoder().decode(UpsertMemoryNoteOperationPayload.self, from: $0)
            }
            return note?.body == row.ownNoteBody
        }
    }
}
