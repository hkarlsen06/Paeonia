import Foundation
@testable import PaeoniaApp

actor VisitJoinServer: MemoryGateway {
    struct Photo: Equatable {
        let linkID: UUID
        let assetID: UUID
        let owner: UUID
        var text: String?
        var isRemoved = false
    }

    let me: UUID
    let partner: UUID
    let coupleID: UUID
    let joinedID: UUID
    let visitID: UUID
    private(set) var title = "Trip"
    private(set) var date = "2026-07-01"
    private(set) var place: MemoryPlace? = MemoryVisitJoinTests.place("Fløyen")
    private(set) var revision = 1
    private(set) var isDeleted = false
    private(set) var notes: [UUID: (body: String, revision: Int)] = [:]
    private(set) var photos: [Photo] = []
    private(set) var placeWrites = 0
    private(set) var attachedAssetIDs: [UUID] = []
    private(set) var attachedMotions: [UUID] = []
    /// The request each create was taken with.
    private var joinedCreates: [UUID: Data] = [:]
    private var losesCreateAnswer = false
    private var createFailure: (any Error)?
    private var updatedAt = Date(timeIntervalSince1970: 100)
    private var onNextLoad: (@Sendable () async throws -> Void)?
    private var attachFailure: (any Error)?
    private var losesAttachAnswer = false
    /// What each attach was taken with.
    private var takenAttaches: [UUID: Data] = [:]
    private let uploads: RefusingUploads?
    /// Every photo, video and clip that went up, by its asset id.
    private var uploaded: Set<UUID> = []
    private var encryptedJoin = false
    private(set) var separate: CreateMemoryOperationPayload?

    private static let notWritable = PaeoniaConvexError.server(code: "42501", message: "memory is not writable")
    private static let conflict = PaeoniaConvexError.server(code: "40001", message: "memory revision conflict")

    private static let duplicate = PaeoniaConvexError.server(
        code: "23505", message: "duplicate key value violates unique constraint \"memory_media_pkey\""
    )
    private static let unusable = PaeoniaConvexError.server(code: "23514", message: "memory media asset is not usable")

    init(
        me: UUID, partner: UUID, coupleID: UUID, joinedID: UUID, visitID: UUID, uploads: RefusingUploads? = nil
    ) {
        self.me = me
        self.partner = partner
        self.coupleID = coupleID
        self.joinedID = joinedID
        self.visitID = visitID
        self.uploads = uploads
    }

    func seedPartner(photo: UUID) {
        notes[partner] = ("Partner's note", 1)
        photos.append(Photo(linkID: photo, assetID: photo, owner: partner))
    }

    /// The person's own note on the joined memory from before the join.
    func seedOwnNote(_ body: String) {
        notes[me] = (body, 1)
    }

    func useEncryptedJoin() {
        encryptedJoin = true
        place = nil
    }

    /// Runs `hook` inside the next read of the memories, before the read answers.
    func runDuringNextLoad(_ hook: @escaping @Sendable () async throws -> Void) {
        onNextLoad = hook
    }

    func loseNextCreateAnswer() {
        losesCreateAnswer = true
    }

    /// Fails the next create before the server takes it.
    func failNextCreate(_ error: any Error) {
        createFailure = error
    }

    /// Refuses every attach, by default the way the server refuses a photo whose upload it can't use.
    func refuseAttach(_ error: (any Error)? = VisitJoinServer.unusable) {
        attachFailure = error
    }

    func loseNextAttachAnswer() {
        losesAttachAnswer = true
    }

    func createMemory(_ payload: CreateMemoryOperationPayload, operation: SyncClientOperation) throws -> UUID {
        defer { createFailure = nil }
        if let createFailure { throw createFailure }
        if encryptedJoin, payload.joinedFrom != nil,
           payload.visitID == nil || CreateMemoryRequest(payload: payload, operation: operation).keepSeparate == true {
            separate = payload
            return payload.memoryID
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let request = try encoder.encode(CreateMemoryRequest(payload: payload, operation: operation))
        if let taken = joinedCreates[operation.id] {
            guard taken == request else {
                throw PaeoniaConvexError.server(code: "23505", message: "client operation replay hash mismatch")
            }
            return joinedID
        }
        let linkIDs = Set(payload.optimisticMedia.map(\.memoryMediaID))
        guard photos.allSatisfy({ !linkIDs.contains($0.linkID) }) else { throw Self.duplicate }
        joinedCreates[operation.id] = request
        // A call's photos join an earlier call's memory and bring nothing else.
        let note = [payload.title == title ? nil : payload.title, payload.noteBody].compactMap(\.self)
        if !encryptedJoin, payload.callID == nil, !note.isEmpty { notes[me] = (note.joined(separator: "\n\n"), 1) }
        photos += payload.optimisticMedia.map {
            Photo(linkID: $0.memoryMediaID, assetID: $0.mediaAssetID, owner: me, text: $0.accessibilityText)
        }
        if !encryptedJoin, place == nil { place = payload.place }
        touch()
        defer { losesCreateAnswer = false }
        if losesCreateAnswer { throw URLError(.networkConnectionLost) }
        return joinedID
    }

    func updateMemory(
        _ payload: UpdateMemoryOperationPayload,
        operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        try requireJoined(payload.memoryID)
        guard payload.expectedRevision == revision else { throw Self.conflict }
        for description in payload.photoDescriptions {
            guard let index = photos.firstIndex(where: { $0.assetID == description.mediaAssetID }),
                  photos[index].owner == me, !photos[index].isRemoved else { throw Self.notWritable }
            photos[index].text = description.text
        }
        title = payload.title
        date = payload.memoryDate
        revision += 1
        touch()
        return nil
    }

    func receipt(for operation: SyncClientOperation) -> OperationAcknowledgment {
        let isTaken = joinedCreates[operation.id] != nil
        return OperationAcknowledgment(committed: isTaken, memoryID: isTaken ? joinedID : nil)
    }

    func useUp(_ create: SyncClientOperation) throws {
        guard joinedCreates[create.id] == nil else { throw PaeoniaConvexError.operationTaken }
    }

    func setMemoryPlace(
        _ payload: SetMemoryPlaceOperationPayload,
        operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        try requireJoined(payload.memoryID)
        place = payload.place
        placeWrites += 1
        touch()
        return nil
    }

    func hideMemory(
        _ payload: HideMemoryOperationPayload,
        operation: SyncClientOperation
    ) throws -> MemoryRevisionResponse? {
        try requireJoined(payload.memoryID)
        guard payload.expectedRevision == revision else { throw Self.conflict }
        isDeleted = true
        touch()
        return nil
    }

    func upsertMemoryNote(
        _ payload: UpsertMemoryNoteOperationPayload,
        operation: SyncClientOperation
    ) throws -> MemoryNoteRevisionResponse? {
        try requireJoined(payload.memoryID)
        let current = notes[me]?.revision ?? 0
        guard (payload.expectedRevision ?? 0) == current else { throw Self.conflict }
        notes[me] = (payload.body, current + 1)
        touch()
        return nil
    }

    func deleteMemoryNote(_ payload: DeleteMemoryNoteOperationPayload, operation: SyncClientOperation) throws {
        try requireJoined(payload.memoryID)
        guard let note = notes[me] else { return }
        guard note.revision == payload.expectedRevision else { throw Self.conflict }
        notes[me] = nil
        touch()
    }

    func attachMemoryMedia(
        _ payload: AttachMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) throws -> [UUID] {
        if let attachFailure { throw attachFailure }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let request = AttachMemoryMediaRequest(payload: payload, operation: operation)
        let data = try encoder.encode(request)
        if let taken = takenAttaches[operation.id] {
            guard taken == data else {
                throw PaeoniaConvexError.server(code: "23505", message: "client operation replay hash mismatch")
            }
            return payload.optimisticMedia.map(\.memoryMediaID)
        }
        try requireJoined(payload.memoryID)
        guard uploaded.isSuperset(of: payload.mediaAssetIDs + request.motionAssetIDs) else { throw Self.unusable }
        guard photos.allSatisfy({ !payload.mediaAssetIDs.contains($0.assetID) }) else { throw Self.duplicate }
        takenAttaches[operation.id] = data
        attachedAssetIDs += payload.mediaAssetIDs
        attachedMotions += request.motionAssetIDs
        photos += payload.optimisticMedia.map {
            Photo(linkID: $0.memoryMediaID, assetID: $0.mediaAssetID, owner: me, text: $0.accessibilityText)
        }
        touch()
        defer { losesAttachAnswer = false }
        if losesAttachAnswer { throw URLError(.networkConnectionLost) }
        return payload.optimisticMedia.map(\.memoryMediaID)
    }

    func removeMemoryMedia(
        _ payload: RemoveMemoryMediaOperationPayload,
        operation: SyncClientOperation
    ) throws -> UUID {
        guard let index = photos.firstIndex(where: { $0.linkID == payload.memoryMediaID }),
              photos[index].owner == me, !photos[index].isRemoved, !isDeleted else {
            throw PaeoniaConvexError.server(code: "42501", message: "memory media is not removable")
        }
        photos[index].isRemoved = true
        touch()
        return payload.memoryMediaID
    }

    func loadMemory(id: UUID) async throws -> MemoryRemoteRow? {
        if let hook = onNextLoad {
            onNextLoad = nil
            try await hook()
        }
        return id == joinedID ? row : nil
    }

    private func requireJoined(_ memoryID: UUID) throws {
        guard memoryID == joinedID, !isDeleted else { throw Self.notWritable }
    }

    private func touch() {
        updatedAt = updatedAt.addingTimeInterval(1)
    }

    private var row: MemoryRemoteRow {
        let states = photos.enumerated().map { index, photo in
            MemoryMediaStateRow(
                memoryMediaID: photo.linkID, mediaAssetID: photo.assetID, ownerUserID: photo.owner,
                sortOrder: index + 1, deletedAt: photo.isRemoved ? updatedAt : nil, moderationStatus: .visible,
                assetDeletedAt: photo.isRemoved ? updatedAt : nil, assetModerationStatus: .visible,
                assetStorageDeleteStatus: photo.isRemoved ? "pending" : "none", mediaType: .image, durationMs: nil,
                motionAssetID: nil, accessibilityText: photo.text,
                updatedAt: updatedAt
            )
        }
        let visible = photos.filter { !$0.isRemoved }
        return MemoryRemoteRow(
            memoryID: joinedID, coupleID: coupleID, title: title, memoryDate: date, place: place,
            createdByUserID: partner, lastEditedByUserID: partner, revision: revision, moderationStatus: .visible,
            deletedAt: isDeleted ? updatedAt : nil, createdAt: Date(timeIntervalSince1970: 50), updatedAt: updatedAt,
            syncUpdatedAt: updatedAt,
            ownNoteID: notes[me].map { _ in UUID() }, ownNoteBody: notes[me]?.body,
            ownNoteRevision: notes[me]?.revision,
            ownNoteUpdatedAt: notes[me].map { _ in updatedAt }, ownNoteDeletedAt: nil,
            ownNoteModerationStatus: notes[me].map { _ in .visible },
            partnerNoteID: UUID(), partnerNoteUserID: partner, partnerNoteBody: notes[partner]?.body,
            partnerNoteRevision: notes[partner]?.revision, partnerNoteUpdatedAt: updatedAt, partnerNoteDeletedAt: nil,
            partnerNoteModerationStatus: .visible,
            memoryMediaIDs: visible.map(\.linkID), mediaAssetIDs: visible.map(\.assetID), memoryMediaStates: states,
            threadID: nil, visitID: visitID, ownNoteBodyRevision: encryptedJoin ? notes[me].map { _ in UUID() } : nil
        )
    }
}

extension VisitJoinServer {
    func visiblePhotos(of owner: UUID) -> [UUID] {
        photos.filter { $0.owner == owner && !$0.isRemoved }.map(\.assetID)
    }

    func visibleLinks(of owner: UUID) -> [UUID] {
        photos.filter { $0.owner == owner && !$0.isRemoved }.map(\.linkID)
    }

    /// Every photo the person ever had on the memory, in the order they came.
    var everAdded: [UUID] { photos.filter { $0.owner == me }.map(\.linkID) }
}

extension VisitJoinServer: MemoryMediaUploading {
    func uploadMedia(
        _ media: MemoryUploadMedia, memoryMediaID: UUID, coupleID: UUID,
        reserveOperation: SyncClientOperation, finalizeOperation: SyncClientOperation
    ) async throws -> MemoryMediaUploadResult {
        let result = try await uploads?.uploadMedia(
            media, memoryMediaID: memoryMediaID, coupleID: coupleID, reserveOperation: reserveOperation,
            finalizeOperation: finalizeOperation
        )
        let assetID = result?.mediaAssetID ?? media.mediaAssetID ?? reserveOperation.id
        uploaded.insert(assetID)
        return MemoryMediaUploadResult(memoryMediaID: memoryMediaID, mediaAssetID: assetID)
    }
}

/// Runs a hook the first time a write is marked failed, which the join does while it holds the
/// waiting memory. A hook that throws simulates the app quitting at that point.
actor HookedPendingStore: PendingSyncOperationPersisting {
    struct Crash: Error {}

    private let inner: any PendingSyncOperationPersisting
    private var hook: (@Sendable () async throws -> Void)?
    /// The launch cleanup has asked which files the queue names.
    private(set) var isReadForCleanup = false
    /// Whether the phone has room to change the writes in line.
    private let isFull: Bool
    /// The app quits instead of putting one more write than this in line.
    private var enqueuesBeforeQuitting: Int

    init(
        _ inner: any PendingSyncOperationPersisting = InMemoryPendingSyncOperationRepository(), isFull: Bool = false,
        enqueuesBeforeQuitting: Int = .max,
        onFirstFailure hook: @escaping @Sendable () async throws -> Void = {}
    ) {
        self.inner = inner
        self.isFull = isFull
        self.enqueuesBeforeQuitting = enqueuesBeforeQuitting
        self.hook = hook
    }

    func markTerminalFailure(clientOperationID: UUID, errorDescription: String, at date: Date) async throws {
        if let hook {
            self.hook = nil
            try await hook()
        }
        try await inner.markTerminalFailure(
            clientOperationID: clientOperationID, errorDescription: errorDescription, at: date
        )
    }

    func enqueue(_ request: PendingSyncOperationRequest) async throws {
        guard enqueuesBeforeQuitting > 0 else { throw CancellationError() }
        enqueuesBeforeQuitting -= 1
        try await inner.enqueue(request)
    }

    func readyOperations(ownerUserID: UUID, limit: Int, now: Date) async throws -> [PendingSyncOperationSnapshot] {
        try await inner.readyOperations(ownerUserID: ownerUserID, limit: limit, now: now)
    }

    func nextPendingOperationDate(ownerUserID: UUID, now: Date) async throws -> Date? {
        try await inner.nextPendingOperationDate(ownerUserID: ownerUserID, now: now)
    }

    func inFlightOperations(ownerUserID: UUID, kind: SyncPendingOperationKind) async throws
        -> [PendingSyncOperationSnapshot] {
        try await inner.inFlightOperations(ownerUserID: ownerUserID, kind: kind)
    }

    func operationsForMediaRetention(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) async throws -> [PendingSyncOperationSnapshot]? {
        isReadForCleanup = true
        return try await inner.operationsForMediaRetention(ownerUserID: ownerUserID, kind: kind)
    }

    func markRefused(clientOperationID: UUID, errorDescription: String, at date: Date) async throws {
        try await inner.markRefused(clientOperationID: clientOperationID, errorDescription: errorDescription, at: date)
    }

    func refusedOperations(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) async throws -> [PendingSyncOperationSnapshot] {
        try await inner.refusedOperations(ownerUserID: ownerUserID, kind: kind)
    }

    func rewrite(_ requestData: [UUID: Data], discarding: Set<UUID>) async throws {
        if isFull { throw CocoaError(.fileWriteOutOfSpace) }
        try await inner.rewrite(requestData, discarding: discarding)
    }

    func givenUpOperations(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) async throws -> [PendingSyncOperationSnapshot] {
        try await inner.givenUpOperations(ownerUserID: ownerUserID, kind: kind)
    }

    func revive(_ clientOperationID: UUID, with requestData: Data) async throws {
        if isFull { throw CocoaError(.fileWriteOutOfSpace) }
        try await inner.revive(clientOperationID, with: requestData)
    }

    func current(_ operation: PendingSyncOperationSnapshot) async throws -> PendingSyncOperationSnapshot? {
        try await inner.current(operation)
    }

    func markSending(clientOperationID: UUID, at date: Date) async throws {
        try await inner.markSending(clientOperationID: clientOperationID, at: date)
    }

    func markSucceeded(clientOperationID: UUID, at date: Date) async throws {
        try await inner.markSucceeded(clientOperationID: clientOperationID, at: date)
    }

    func markRetryableFailure(
        clientOperationID: UUID,
        failure: PendingSyncFailure,
        nextRetryAt: Date?,
        at date: Date
    ) async throws {
        try await inner.markRetryableFailure(
            clientOperationID: clientOperationID, failure: failure, nextRetryAt: nextRetryAt, at: date
        )
    }

    func deleteCompleted(ownerUserID: UUID) async throws {
        try await inner.deleteCompleted(ownerUserID: ownerUserID)
    }

    func resetInFlight(ownerUserID: UUID) async throws {
        try await inner.resetInFlight(ownerUserID: ownerUserID)
    }
}

/// An edit started from inside the join, awaited after it.
actor LateEdit {
    private var task: Task<Void, any Error>?

    func start(_ work: @escaping @Sendable () async throws -> Void) {
        task = Task { try await work() }
    }

    func finish() async throws {
        try await task?.value
    }
}
