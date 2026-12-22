import Foundation
import Testing
@testable import PaeoniaApp

/// How queued memory writes settle when the partner got there first: a revision
/// conflict is rebased on the server copy instead of leaving the memory stuck, and a
/// write to a memory the partner deleted stops retrying and shows the deletion.
struct MemoryPendingOperationHandlerTests {
    let ownerUserID = UUID()
    let coupleID = UUID()
    let memoryID = UUID()

    @Test func updateConflictKeepsThePartnersDateWhenOnlyTheTitleChanged() async throws {
        let gateway = ScriptedMemoryGateway(
            rows: [serverRow(title: "Partner title", memoryDate: "2026-07-01", revision: 5)],
            updateFailures: [conflict]
        )
        let handler = UpdateMemoryPendingOperationHandler(
            gateway: gateway,
            memoryStore: InMemoryMemoryRecordRepository()
        )
        let payload = UpdateMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: 3,
            title: "My title",
            memoryDate: "2026-06-30",
            baseTitle: "Old title",
            baseMemoryDate: "2026-06-30"
        )

        let result = try await handler.send(snapshot(.updateMemory, payload), context: context())

        #expect(result == .succeeded)
        let sent = await gateway.updates
        #expect(sent.count == 2)
        let rebased = try #require(sent.last)
        #expect(rebased.title == "My title")
        #expect(rebased.memoryDate == "2026-07-01")
        #expect(rebased.expectedRevision == 5)
    }

    @Test func updateConflictWithNothingLeftToChangeSucceedsWithoutResending() async throws {
        let gateway = ScriptedMemoryGateway(
            rows: [serverRow(title: "Same title", memoryDate: "2026-06-30", revision: 4)],
            updateFailures: [conflict]
        )
        let handler = UpdateMemoryPendingOperationHandler(
            gateway: gateway,
            memoryStore: InMemoryMemoryRecordRepository()
        )
        let payload = UpdateMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: 2,
            title: "Same title",
            memoryDate: "2026-06-30",
            baseTitle: "Old title",
            baseMemoryDate: "2026-06-30"
        )

        let result = try await handler.send(snapshot(.updateMemory, payload), context: context())

        #expect(result == .succeeded)
        #expect(await gateway.updates.count == 1)
    }

    @Test func aNoteForAMemoryThePartnerDeletedStopsRetryingAndShowsTheDeletion() async throws {
        let store = InMemoryMemoryRecordRepository()
        let service = MemoryDataService(
            memoryStore: store,
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        try await store.saveRemote(
            [serverRow(title: "Trip", revision: 1)],
            ownerUserID: ownerUserID,
            mergePolicy: .overwriteLocalChanges
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        _ = try await service.upsertMemoryNote(
            ownerUserID: ownerUserID,
            memoryID: memoryID,
            expectedRevision: nil,
            body: "Written offline",
            operation: operation
        )
        let gateway = ScriptedMemoryGateway(
            rows: [serverRow(title: "Trip", revision: 2, deletedAt: Date(timeIntervalSince1970: 300))],
            noteFailures: [notWritable]
        )
        let handler = UpsertMemoryNotePendingOperationHandler(gateway: gateway, memoryStore: store)
        let payload = UpsertMemoryNoteOperationPayload(memoryID: memoryID, expectedRevision: 0, body: "Written offline")

        let result = try await handler.send(
            snapshot(.upsertMemoryNote, payload, operation: operation),
            context: context()
        )

        guard case .terminalFailure = result else {
            Issue.record("Expected the write to stop retrying, got \(result)")
            return
        }
        let local = try #require(await store.load(ownerUserID: ownerUserID, memoryID: memoryID))
        #expect(local.snapshot.deletedAt != nil)
        #expect(local.syncStatus == .clean)
    }

    @Test func aRefusedWriteToAMemoryThatStillExistsIsRetriedLater() async throws {
        let gateway = ScriptedMemoryGateway(
            rows: [serverRow(title: "Trip", revision: 1)],
            noteFailures: [notWritable]
        )
        let handler = UpsertMemoryNotePendingOperationHandler(
            gateway: gateway,
            memoryStore: InMemoryMemoryRecordRepository()
        )
        let payload = UpsertMemoryNoteOperationPayload(memoryID: memoryID, expectedRevision: 0, body: "Hello")

        await #expect(throws: PaeoniaConvexError.self) {
            try await handler.send(snapshot(.upsertMemoryNote, payload), context: context())
        }
    }

    /// A check on the server (here a title over the length limit) will never pass on a
    /// retry, so the write stops instead of holding up newer edits. The text stays on
    /// this phone for the person to shorten.
    @Test func aTitleTheServerRefusesStopsRetryingAndKeepsTheText() async throws {
        let store = InMemoryMemoryRecordRepository()
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let service = MemoryDataService(memoryStore: store, pendingOperationStore: pendingStore)
        try await store.saveRemote(
            [serverRow(title: "Trip", revision: 1)],
            ownerUserID: ownerUserID,
            mergePolicy: .overwriteLocalChanges
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        _ = try await service.updateMemory(
            ownerUserID: ownerUserID,
            memoryID: memoryID,
            expectedRevision: 1,
            title: "Edited title",
            memoryDate: "2026-06-30",
            operation: operation
        )
        let gateway = ScriptedMemoryGateway(
            rows: [serverRow(title: "Trip", revision: 1)],
            updateFailures: [PaeoniaConvexError.server(code: "23514", message: "memory title is too long")]
        )
        let handler = UpdateMemoryPendingOperationHandler(gateway: gateway, memoryStore: store)
        let payload = UpdateMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: 1,
            title: "Edited title",
            memoryDate: "2026-06-30",
            baseTitle: "Trip",
            baseMemoryDate: "2026-06-30"
        )

        let result = try await handler.send(
            snapshot(.updateMemory, payload, operation: operation),
            context: context()
        )

        guard case .terminalFailure = result else {
            Issue.record("Expected the write to stop retrying, got \(result)")
            return
        }
        let local = try #require(await store.load(ownerUserID: ownerUserID, memoryID: memoryID))
        #expect(local.snapshot.title == "Edited title")
    }

    @Test func deleteConflictStillDeletesAtTheServersRevision() async throws {
        let gateway = ScriptedMemoryGateway(
            rows: [serverRow(title: "Partner edit", revision: 7)],
            hideFailures: [conflict]
        )
        let handler = HideMemoryPendingOperationHandler(
            gateway: gateway,
            memoryStore: InMemoryMemoryRecordRepository()
        )
        let payload = HideMemoryOperationPayload(memoryID: memoryID, expectedRevision: 6)

        let result = try await handler.send(snapshot(.hideMemory, payload), context: context())

        #expect(result == .succeeded)
        #expect(await gateway.hides.map(\.expectedRevision) == [6, 7])
    }

    @Test func removingAPhotoThatIsAlreadyGoneSucceeds() async throws {
        let gateway = ScriptedMemoryGateway(
            rows: [serverRow(title: "Trip", revision: 1)],
            removeFailures: [notWritable]
        )
        let handler = RemoveMemoryMediaPendingOperationHandler(
            gateway: gateway,
            memoryStore: InMemoryMemoryRecordRepository()
        )
        let payload = RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: UUID())

        let result = try await handler.send(snapshot(.removeMemoryMedia, payload), context: context())

        #expect(result == .succeeded)
    }

    /// The outbox sends a new removal at once, while the photo's failed upload waits for its retry.
    @Test func aPhotoRemovedBeforeItsUploadGotThroughIsNeverSent() async throws {
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let retryAt = Date(timeIntervalSinceNow: 60)
        let photo = queuedPhoto()
        let adding = try await enqueue(
            .attachMemoryMedia, attaching([photo]), sequence: 1, retryAt: retryAt, in: pendingStore
        )
        let removal = RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: photo.memoryMediaID)
        let removing = try await enqueue(.removeMemoryMedia, removal, sequence: 2, in: pendingStore)
        let gateway = ScriptedMemoryGateway(
            rows: [serverRow(title: "Trip", revision: 1)], removeFailures: [notWritable]
        )
        let store = InMemoryMemoryRecordRepository()
        let uploader = MemoryTestMediaUploader()

        let removed = try await RemoveMemoryMediaPendingOperationHandler(gateway: gateway, memoryStore: store)
            .send(removing, context: context(pendingStore: pendingStore))
        #expect(removed == .retry(after: retryAt))

        let added = try await AttachMemoryMediaPendingOperationHandler(
            gateway: gateway, memoryStore: store, uploader: uploader
        ).send(adding, context: context(pendingStore: pendingStore))
        #expect(added == .succeeded)
        #expect(await uploader.uploadCount == 0)
        #expect(await gateway.attaches.isEmpty)
    }

    @Test func removingOnePhotoStillSendsTheOthersAddedWithIt() async throws {
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let (kept, wrong) = (queuedPhoto(), queuedPhoto())
        let adding = try await enqueue(.attachMemoryMedia, attaching([kept, wrong]), sequence: 1, in: pendingStore)
        let removal = RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: wrong.memoryMediaID)
        _ = try await enqueue(.removeMemoryMedia, removal, sequence: 2, in: pendingStore)
        let gateway = ScriptedMemoryGateway(rows: [serverRow(title: "Trip", revision: 1)])

        let added = try await AttachMemoryMediaPendingOperationHandler(
            gateway: gateway, memoryStore: InMemoryMemoryRecordRepository(), uploader: MemoryTestMediaUploader()
        ).send(adding, context: context(pendingStore: pendingStore))

        #expect(added == .succeeded)
        #expect(await gateway.attaches.map(\.mediaAssetIDs) == [[kept.mediaAssetID]])
    }

    /// The same for a photo the new memory itself carries.
    @Test func aPhotoRemovedBeforeItsNewMemoryWasSentIsNeverSent() async throws {
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let retryAt = Date(timeIntervalSinceNow: 60)
        let (kept, wrong) = (queuedPhoto(), queuedPhoto())
        let creating = try await enqueue(
            .createMemory, creating([kept, wrong]), sequence: 1, retryAt: retryAt, in: pendingStore
        )
        let removal = RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: wrong.memoryMediaID)
        let removing = try await enqueue(.removeMemoryMedia, removal, sequence: 2, in: pendingStore)
        // The partner's phone already made the memory of the same call.
        let gateway = ScriptedMemoryGateway(
            rows: [serverRow(title: "Trip", revision: 1)], removeFailures: [notWritable]
        )
        let store = InMemoryMemoryRecordRepository()
        let uploader = MemoryTestMediaUploader()

        let removed = try await RemoveMemoryMediaPendingOperationHandler(gateway: gateway, memoryStore: store)
            .send(removing, context: context(pendingStore: pendingStore))
        #expect(removed == .retry(after: retryAt))

        let created = try await CreateMemoryPendingOperationHandler(
            gateway: gateway, memoryStore: store, uploader: uploader
        ).send(creating, context: context(pendingStore: pendingStore))
        #expect(created == .succeeded)
        #expect(await uploader.calls.map(\.mediaAssetID) == [kept.mediaAssetID])
        #expect(await gateway.creates.map(\.mediaAssetIDs) == [[kept.mediaAssetID]])
    }

    /// An earlier try made the memory with the photo and its answer was lost. The server refuses the
    /// changed request, and the original one returns the memory, so the removal can follow.
    @Test func aPhotoRemovedAfterItsNewMemoryWasMadeDoesNotHoldTheMemoryBack() async throws {
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let (kept, wrong) = (queuedPhoto(), queuedPhoto())
        let creating = try await enqueue(.createMemory, creating([kept, wrong]), sequence: 1, in: pendingStore)
        let removal = RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: wrong.memoryMediaID)
        _ = try await enqueue(.removeMemoryMedia, removal, sequence: 2, in: pendingStore)
        let mismatch = PaeoniaConvexError.server(code: "23505", message: "client operation replay hash mismatch")
        for failures in [[mismatch], [mismatch, mismatch]] {
            let gateway = ScriptedMemoryGateway(
                rows: [serverRow(title: "Trip", revision: 1)], createFailures: failures
            )
            let created = try await CreateMemoryPendingOperationHandler(
                gateway: gateway, memoryStore: InMemoryMemoryRecordRepository(), uploader: MemoryTestMediaUploader()
            ).send(creating, context: context(pendingStore: pendingStore))
            #expect(created == .succeeded)
            #expect(await gateway.creates.last?.mediaAssetIDs == [kept.mediaAssetID, wrong.mediaAssetID])
        }
    }

    /// The server refuses a memory with no photo and no note, and the person kept the memory.
    @Test func aNewMemoryWhoseOnlyPhotoWasRemovedIsStillSent() async throws {
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let photo = queuedPhoto()
        let creating = try await enqueue(.createMemory, creating([photo]), sequence: 1, in: pendingStore)
        let removal = RemoveMemoryMediaOperationPayload(memoryID: memoryID, memoryMediaID: photo.memoryMediaID)
        _ = try await enqueue(.removeMemoryMedia, removal, sequence: 2, in: pendingStore)
        let gateway = ScriptedMemoryGateway(rows: [serverRow(title: "Trip", revision: 1)])

        let created = try await CreateMemoryPendingOperationHandler(
            gateway: gateway, memoryStore: InMemoryMemoryRecordRepository(), uploader: MemoryTestMediaUploader()
        ).send(creating, context: context(pendingStore: pendingStore))

        #expect(created == .succeeded)
        #expect(await gateway.creates.map(\.mediaAssetIDs) == [[photo.mediaAssetID]])
    }

    @Test func aNewerEditWaitsForAnOlderEditThatIsRetrying() async throws {
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let clientID = UUID()
        let olderRetry = Date(timeIntervalSinceNow: 60)
        try await enqueueRetryingUpdate(
            title: "Beach",
            operation: SyncClientOperation(clientID: clientID, clientSequence: 1),
            retryAt: olderRetry,
            in: pendingStore
        )
        let gateway = ScriptedMemoryGateway(rows: [serverRow(title: "Original", revision: 1)])
        let handler = UpdateMemoryPendingOperationHandler(
            gateway: gateway,
            memoryStore: InMemoryMemoryRecordRepository()
        )
        let newerPayload = UpdateMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: 2,
            title: "Holiday",
            memoryDate: "2026-06-30",
            baseTitle: nil,
            baseMemoryDate: "2026-06-01"
        )
        let newer = SyncClientOperation(
            clientID: clientID,
            clientSequence: 2,
            localCreatedAt: Date(timeIntervalSinceNow: 1)
        )

        let result = try await handler.send(
            snapshot(.updateMemory, newerPayload, operation: newer),
            context: context(pendingStore: pendingStore)
        )

        #expect(result == .retry(after: olderRetry))
        #expect(await gateway.updates.isEmpty)
    }

    @Test func anEditBasedOnAnOutdatedReadIsRefusedLocally() async throws {
        let store = InMemoryMemoryRecordRepository()
        let pendingStore = InMemoryPendingSyncOperationRepository()
        let service = MemoryDataService(memoryStore: store, pendingOperationStore: pendingStore)
        try await store.saveRemote(
            [serverRow(title: "Partner's newer title", revision: 2)],
            ownerUserID: ownerUserID,
            mergePolicy: .overwriteLocalChanges
        )

        await #expect(throws: MemoryDataServiceError.staleRevision) {
            try await service.updateMemory(
                ownerUserID: ownerUserID,
                memoryID: memoryID,
                expectedRevision: 1,
                title: "Old title",
                memoryDate: "2026-07-01",
                operation: SyncClientOperation(clientID: UUID(), clientSequence: 1)
            )
        }
        #expect(try await pendingStore.inFlightOperations(ownerUserID: ownerUserID, kind: .updateMemory).isEmpty)
    }
}

// MARK: - Fixtures

extension MemoryPendingOperationHandlerTests {
    private var conflict: PaeoniaConvexError {
        .server(code: "40001", message: "memory revision conflict")
    }

    var notWritable: PaeoniaConvexError {
        .server(code: "42501", message: "active entitled memory access is required")
    }

    func serverRow(
        title: String,
        memoryDate: String = "2026-06-30",
        revision: Int,
        deletedAt: Date? = nil
    ) -> MemoryRemoteRow {
        .fixture(
            ownerUserID: ownerUserID,
            memoryID: memoryID,
            coupleID: coupleID,
            title: title,
            memoryDate: memoryDate,
            revision: revision,
            deletedAt: deletedAt,
            syncUpdatedAt: Date(timeIntervalSince1970: 200)
        )
    }

    func snapshot(
        _ kind: SyncPendingOperationKind,
        _ payload: some Encodable,
        operation: SyncClientOperation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
    ) throws -> PendingSyncOperationSnapshot {
        PendingSyncOperationSnapshot(
            ownerUserID: ownerUserID,
            operation: operation,
            operationKind: kind,
            idempotencyScope: "memory",
            requestHash: nil,
            requestData: try JSONEncoder().encode(payload),
            status: .queued,
            attemptCount: 0,
            lastAttemptAt: nil,
            nextRetryAt: nil,
            lastError: nil,
            completedAt: nil
        )
    }

    private func queuedPhoto() -> MemoryQueuedUpload {
        MemoryQueuedUpload(
            mediaAssetID: UUID(), memoryMediaID: UUID(), coupleID: coupleID,
            local: .photo(Data([1]), mimeType: "image/jpeg", fileExtension: "jpg"),
            width: 1, height: 1, durationMs: nil, accessibilityText: "Photo",
            reserveOperation: SyncClientOperation(clientID: UUID(), clientSequence: 1),
            finalizeOperation: SyncClientOperation(clientID: UUID(), clientSequence: 2)
        )
    }

    private func attaching(_ photos: [MemoryQueuedUpload]) -> AttachMemoryMediaOperationPayload {
        AttachMemoryMediaOperationPayload(
            memoryID: memoryID, mediaAssetIDs: photos.map(\.mediaAssetID),
            optimisticMedia: photos.map {
                MemoryMediaSnapshot(
                    memoryMediaID: $0.memoryMediaID, mediaAssetID: $0.mediaAssetID, ownerUserID: ownerUserID,
                    sortOrder: 0, updatedAt: Date()
                )
            },
            uploads: photos
        )
    }

    private func creating(_ photos: [MemoryQueuedUpload]) -> CreateMemoryOperationPayload {
        let media = attaching(photos)
        return CreateMemoryOperationPayload(
            memoryID: memoryID, coupleID: coupleID, title: "Trip", memoryDate: "2026-06-30", noteBody: nil,
            mediaAssetIDs: media.mediaAssetIDs, optimisticMedia: media.optimisticMedia, place: nil, uploads: photos
        )
    }

    private func enqueue(
        _ kind: SyncPendingOperationKind, _ payload: some Encodable, sequence: Int, retryAt: Date? = nil,
        in pendingStore: InMemoryPendingSyncOperationRepository
    ) async throws -> PendingSyncOperationSnapshot {
        let operation = SyncClientOperation(
            clientID: UUID(), clientSequence: Int64(sequence),
            localCreatedAt: Date(timeIntervalSinceNow: Double(sequence - 10))
        )
        let queued = try snapshot(kind, payload, operation: operation)
        try await pendingStore.enqueue(PendingSyncOperationRequest(
            ownerUserID: ownerUserID, operation: operation, operationKind: kind, idempotencyScope: "memory",
            requestData: queued.requestData
        ))
        if let retryAt {
            try await pendingStore.markRetryableFailure(
                clientOperationID: operation.id,
                failure: PendingSyncFailure(kind: .offline, description: "offline"),
                nextRetryAt: retryAt, at: Date()
            )
        }
        return queued
    }

    private func enqueueRetryingUpdate(
        title: String,
        operation: SyncClientOperation,
        retryAt: Date,
        in pendingStore: InMemoryPendingSyncOperationRepository
    ) async throws {
        let payload = UpdateMemoryOperationPayload(
            memoryID: memoryID,
            expectedRevision: 1,
            title: title,
            memoryDate: "2026-06-30",
            baseTitle: nil,
            baseMemoryDate: "2026-06-01"
        )
        try await pendingStore.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: ownerUserID,
                operation: operation,
                operationKind: .updateMemory,
                idempotencyScope: "memory",
                requestData: try JSONEncoder().encode(payload)
            )
        )
        try await pendingStore.markRetryableFailure(
            clientOperationID: operation.id,
            failure: PendingSyncFailure(kind: .offline, description: "offline"),
            nextRetryAt: retryAt,
            at: Date()
        )
    }

    func context(
        pendingStore: any PendingSyncOperationPersisting = InMemoryPendingSyncOperationRepository()
    ) -> SyncContext {
        SyncContext(
            session: SyncSession(userID: ownerUserID),
            reason: .localChange,
            pendingOperationStore: pendingStore
        )
    }
}

/// A gateway that fails each kind of write with the given errors, in order, and then
/// succeeds. `loadMemories` returns `rows` once, as the server's only page, or with
/// `shortPages` set, `rows` in order a few at a time, as pages that ended early after many photos.
actor ScriptedMemoryGateway: MemoryGateway {
    private let rows: [MemoryRemoteRow]
    var shortPages: Int?
    private var createFailures: [PaeoniaConvexError]
    private var updateFailures: [PaeoniaConvexError]
    private var hideFailures: [PaeoniaConvexError]
    private var noteFailures: [PaeoniaConvexError]
    private var removeFailures: [PaeoniaConvexError]
    private var placeFailures: [PaeoniaConvexError]
    private(set) var updates: [UpdateMemoryOperationPayload] = []
    private(set) var places: [SetMemoryPlaceOperationPayload] = []
    private(set) var hides: [HideMemoryOperationPayload] = []
    private(set) var attaches: [AttachMemoryMediaOperationPayload] = []
    private(set) var creates: [CreateMemoryOperationPayload] = []
    /// The id `createMemory` answers with, when the server added the new memory to another one.
    private let joinedMemoryID: UUID?

    init(
        rows: [MemoryRemoteRow],
        createFailures: [PaeoniaConvexError] = [],
        updateFailures: [PaeoniaConvexError] = [],
        hideFailures: [PaeoniaConvexError] = [],
        noteFailures: [PaeoniaConvexError] = [],
        removeFailures: [PaeoniaConvexError] = [],
        placeFailures: [PaeoniaConvexError] = [],
        joinedMemoryID: UUID? = nil
    ) {
        self.rows = rows
        self.joinedMemoryID = joinedMemoryID
        self.createFailures = createFailures
        self.updateFailures = updateFailures
        self.hideFailures = hideFailures
        self.noteFailures = noteFailures
        self.removeFailures = removeFailures
        self.placeFailures = placeFailures
    }

    func loadMemories(updatedAfter _: Date?, cursorMemoryID: UUID?, limit _: Int) throws -> [MemoryRemoteRow] {
        let start = cursorMemoryID.flatMap { id in rows.firstIndex { $0.memoryID == id } }.map { $0 + 1 } ?? 0
        return Array(rows[start...].prefix(shortPages ?? rows.count))
    }

    func createMemory(_ payload: CreateMemoryOperationPayload, operation: SyncClientOperation) throws -> UUID {
        creates.append(payload)
        if !createFailures.isEmpty { throw createFailures.removeFirst() }
        return joinedMemoryID ?? payload.memoryID
    }

    func updateMemory(
        _ payload: UpdateMemoryOperationPayload,
        operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        updates.append(payload)
        if !updateFailures.isEmpty { throw updateFailures.removeFirst() }
        return nil
    }

    func setMemoryPlace(
        _ payload: SetMemoryPlaceOperationPayload,
        operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        places.append(payload)
        if !placeFailures.isEmpty { throw placeFailures.removeFirst() }
        return nil
    }

    func hideMemory(
        _ payload: HideMemoryOperationPayload,
        operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        hides.append(payload)
        if !hideFailures.isEmpty { throw hideFailures.removeFirst() }
        return nil
    }

    func upsertMemoryNote(
        _ payload: UpsertMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) throws -> MemoryNoteRevisionResponse? {
        if !noteFailures.isEmpty { throw noteFailures.removeFirst() }
        return nil
    }

    func deleteMemoryNote(_ payload: DeleteMemoryNoteOperationPayload, operation: SyncClientOperation) {}

    func attachMemoryMedia(
        _ payload: AttachMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) throws -> [UUID] {
        attaches.append(payload)
        return payload.optimisticMedia.map(\.memoryMediaID)
    }

    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) throws -> UUID {
        if !removeFailures.isEmpty { throw removeFailures.removeFirst() }
        return payload.memoryMediaID
    }
}
