import Foundation

/// Puts a photo or video that gets a new id into the local caches, so the memory shows it before it uploads.
typealias MemoryUploadCaching = @MainActor @Sendable (_ upload: MemoryQueuedUpload, _ ownerUserID: UUID) async -> Void

extension MemoryDataService {
    /// The memories with something the server refused, either the memory itself or a change to it.
    func memoriesNotSent(ownerUserID: UUID) async throws -> Set<UUID> {
        var memoryIDs: Set<UUID> = []
        for kind in MemoryPendingOperationRefresh.memoryWriteKinds {
            memoryIDs.formUnion(
                try await pendingOperationStore.refusedOperations(ownerUserID: ownerUserID, kind: kind)
                    .compactMap { $0.requestData.flatMap(MemoryPendingOperationRefresh.memoryID(in:)) }
            )
        }
        return memoryIDs
    }

    /// "Try again" on a memory the server refused, or refused a change to. A write that has not changed
    /// goes back in line under the same operation ID. One the person changed since goes as they have it
    /// now, under a new operation ID, because the encryption never seals two texts for one ID. The server
    /// made nothing of the old one, so there can't be two memories.
    func sendAgain(
        ownerUserID: UUID, memoryID: UUID, privacyToken: LocalPrivacyWriteGuard.Token?,
        caching cache: MemoryUploadCaching
    ) async throws {
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        var unchanged: Set<UUID> = []
        for write in try await MemoryPendingOperationRefresh.refusedWrites(
            on: memoryID, owner: ownerUserID, in: pendingOperationStore
        ) {
            let record = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
            let isResent = switch write.operationKind {
            case .createMemory:
                try await resendMemory(write, record, privacyToken: privacyToken, caching: cache)
            case .attachMemoryMedia:
                try await resendPhotos(write, record, privacyToken: privacyToken, caching: cache)
            default:
                false
            }
            if !isResent { unchanged.insert(write.operation.id) }
        }
        try await pendingOperationStore.requeue(unchanged)
    }

    /// The refused writes of these kinds, which a new change to the memory takes the place of.
    func refusedChanges(
        _ kinds: [SyncPendingOperationKind], on memoryID: UUID, ownerUserID: UUID
    ) async throws -> [PendingSyncOperationSnapshot] {
        try await MemoryPendingOperationRefresh.refusedWrites(
            on: memoryID, owner: ownerUserID, kinds: kinds, in: pendingOperationStore
        )
    }

    /// Returns false when the memory can go as it is.
    private func resendMemory(
        _ write: PendingSyncOperationSnapshot, _ record: MemoryRecord,
        privacyToken: LocalPrivacyWriteGuard.Token?, caching cache: MemoryUploadCaching
    ) async throws -> Bool {
        let decoder = JSONDecoder()
        let queued = try decoder.decodeQueuedPayload(
            CreateMemoryOperationPayload.self, from: write.requestData ?? Data()
        )
        let owner = write.ownerUserID
        var memory = queued
        var photos = PhotosToResend(queued.uploads)
        for change in try await MemoryPendingOperationRefresh.writesBehind(
            queued.memoryID, owner: owner, in: pendingOperationStore
        ) {
            guard let data = change.requestData else { continue }
            switch change.operationKind {
            case .updateMemory:
                let edit = try decoder.decodeQueuedPayload(UpdateMemoryOperationPayload.self, from: data)
                (memory.title, memory.memoryDate) = (edit.title, edit.memoryDate)
                photos.take(edit, change.operation, sendsWords: true)
            // The memory of a call goes up with photos only, so its place and note stay in line behind it.
            case .setMemoryPlace where queued.callID == nil:
                memory.place = try decoder.decodeQueuedPayload(SetMemoryPlaceOperationPayload.self, from: data).place
                photos.replaced.insert(change.operation.id)
            case .upsertMemoryNote where queued.callID == nil:
                memory.noteBody = try decoder
                    .decodeQueuedPayload(UpsertMemoryNoteOperationPayload.self, from: data).body
                photos.replaced.insert(change.operation.id)
            default:
                continue
            }
        }
        photos.renew(after: write)
        memory.uploads = photos.uploads
        memory.optimisticMedia = photos.shown(memory.optimisticMedia)
        memory.mediaAssetIDs = memory.optimisticMedia.map(\.mediaAssetID)
        guard memory != queued else { return false }
        try await resend(memory, .createMemory, photos, write, record, privacyToken: privacyToken, caching: cache)
        return true
    }

    /// Returns false when the photos can go as they are.
    private func resendPhotos(
        _ write: PendingSyncOperationSnapshot, _ record: MemoryRecord,
        privacyToken: LocalPrivacyWriteGuard.Token?, caching cache: MemoryUploadCaching
    ) async throws -> Bool {
        let decoder = JSONDecoder()
        let queued = try decoder.decodeQueuedPayload(
            AttachMemoryMediaOperationPayload.self, from: write.requestData ?? Data()
        )
        let refresh = MemoryPendingOperationRefresh.self
        let owner = write.ownerUserID
        let visible = Set(record.snapshot.media.filter(\.isVisible).map(\.memoryMediaID))
        let removed = Set(queued.optimisticMedia.map(\.memoryMediaID)).subtracting(visible)
        var attach = queued.without(removed)
        guard !attach.optimisticMedia.isEmpty else {
            try await refresh.discard([write], in: pendingOperationStore)
            return true
        }
        var photos = PhotosToResend(attach.uploads)
        let edits = try await pendingOperationStore.inFlightOperations(ownerUserID: owner, kind: .updateMemory)
            + pendingOperationStore.refusedOperations(ownerUserID: owner, kind: .updateMemory)
        for change in edits.sorted(by: { $0.isOlder(than: $1) }) {
            guard let data = change.requestData, refresh.memoryID(in: data) == queued.memoryID else { continue }
            let edit = try decoder.decodeQueuedPayload(UpdateMemoryOperationPayload.self, from: data)
            photos.take(edit, change.operation, sendsWords: false)
        }
        photos.renew(after: write)
        attach.uploads = photos.uploads
        attach.optimisticMedia = photos.shown(attach.optimisticMedia)
        attach.mediaAssetIDs = attach.optimisticMedia.map(\.mediaAssetID)
        guard attach != queued else { return false }
        try await resend(attach, .attachMemoryMedia, photos, write, record, privacyToken: privacyToken, caching: cache)
        MemoryQueuedUploads.deleteFiles(of: queued.uploads.filter { removed.contains($0.memoryMediaID) })
        return true
    }

    // swiftlint:disable function_parameter_count
    /// Saves the memory as it looks now and the write that sends it, in place of the ones it takes over.
    private func resend(
        _ payload: some Encodable, _ kind: SyncPendingOperationKind, _ photos: PhotosToResend,
        _ write: PendingSyncOperationSnapshot, _ record: MemoryRecord,
        privacyToken: LocalPrivacyWriteGuard.Token?, caching cache: MemoryUploadCaching
    ) async throws {
    // swiftlint:enable function_parameter_count
        let owner = write.ownerUserID
        for upload in photos.renewed { await cache(upload, owner) }
        let scope = "memory:\(record.snapshot.memoryID.uuidString.lowercased())"
        // These go in line before what they replace leaves it, so a crash in between loses no text.
        for edit in photos.leftEdits {
            try await enqueue(
                ownerUserID: owner, operation: edit.operation, kind: .updateMemory, scope: scope, payload: edit.payload,
                privacyToken: privacyToken
            )
        }
        let operation = write.operation.inTheSamePlace()
        var request = try request(
            ownerUserID: owner, operation: operation, kind: kind, scope: write.idempotencyScope,
            payload: payload, privacyToken: privacyToken
        )
        request.replacing = photos.replaced.union([write.operation.id])
        let media = photos.shown(record.snapshot.media)
        let now = SyncClientOperation(
            id: operation.id, clientID: operation.clientID, clientSequence: operation.clientSequence
        )
        let next = self.record(
            from: record, operation: now, syncStatus: .dirty,
            visibleMediaAssetIDs: media.filter(\.isVisible).map(\.mediaAssetID), media: media
        )
        try await memoryStore.saveLocal(next, sending: request, in: pendingOperationStore)
    }
}

/// The photos and videos of a refused write, as they go up the next time.
private nonisolated struct PhotosToResend {
    /// The server deletes an upload that nothing has used for seven days.
    private static let uploadLifetime: TimeInterval = 6 * 24 * 3_600

    private(set) var uploads: [MemoryQueuedUpload]
    /// The uploads that got new ids.
    private(set) var renewed: [MemoryQueuedUpload] = []
    /// Queued changes that go up with the refused write now.
    var replaced: Set<UUID> = []
    /// What is left of a replaced edit.
    private(set) var leftEdits: [(operation: SyncClientOperation, payload: UpdateMemoryOperationPayload)] = []
    private var descriptions: [UUID: String] = [:]

    init(_ uploads: [MemoryQueuedUpload]) {
        self.uploads = uploads
    }

    /// Takes the descriptions of these photos out of a queued edit, because they go up with the photos.
    /// `sendsWords` says that the refused write also sends the edit's title and date.
    mutating func take(_ edit: UpdateMemoryOperationPayload, _ operation: SyncClientOperation, sendsWords: Bool) {
        let assetIDs = Set(uploads.map(\.mediaAssetID))
        let mine = edit.photoDescriptions.filter { assetIDs.contains($0.mediaAssetID) }
        guard sendsWords || !mine.isEmpty else { return }
        for description in mine { descriptions[description.mediaAssetID] = description.text }
        replaced.insert(operation.id)
        let left = edit.describing(edit.photoDescriptions.filter { !assetIDs.contains($0.mediaAssetID) })
        let hasWords = left.title != left.baseTitle || left.memoryDate != left.baseMemoryDate
        guard !left.photoDescriptions.isEmpty || (hasWords && !sendsWords) else { return }
        leftEdits.append((operation.inTheSamePlace(), left))
    }

    /// Gives an upload new ids when the server no longer has it, or when its description changed. The
    /// description is sealed for the upload's operation, like every other text.
    mutating func renew(after write: PendingSyncOperationSnapshot) {
        let isGone = write.lastError.flatMap(MemoryRefusal.init(rawValue:)) == .upload
        let cutoff = Date().addingTimeInterval(-Self.uploadLifetime)
        uploads = uploads.map { upload in
            let text = descriptions[upload.mediaAssetID] ?? upload.accessibilityText
            guard isGone || upload.reserveOperation.localCreatedAt < cutoff || text != upload.accessibilityText
            else { return upload }
            let next = upload.withNewIDs(describedAs: text)
            renewed.append(next)
            return next
        }
    }

    /// The memory's photos with the ids they upload under.
    func shown(_ media: [MemoryMediaSnapshot]) -> [MemoryMediaSnapshot] {
        let byID = Dictionary(uploads.map { ($0.memoryMediaID, $0) }, uniquingKeysWith: { $1 })
        return media.map { item in byID[item.memoryMediaID].map(item.uploading) ?? item }
    }
}

extension UpdateMemoryOperationPayload {
    /// This edit, carrying the refused ones it takes the place of: what they changed, on top of the memory
    /// they started from.
    nonisolated func including(_ refused: [Self]) -> Self {
        guard let first = refused.first else { return self }
        let descriptions = Dictionary(
            (refused.flatMap(\.photoDescriptions) + photoDescriptions).map { ($0.mediaAssetID, $0) },
            uniquingKeysWith: { $1 }
        )
        return Self(
            memoryID: memoryID, expectedRevision: first.expectedRevision, title: title, memoryDate: memoryDate,
            baseTitle: first.baseTitle, baseMemoryDate: first.baseMemoryDate,
            photoDescriptions: descriptions.values.sorted { $0.mediaAssetID.uuidString < $1.mediaAssetID.uuidString }
        )
    }
}

extension MemoryQueuedUpload {
    fileprivate nonisolated func withNewIDs(describedAs text: String) -> Self {
        Self(
            mediaAssetID: UUID(), memoryMediaID: memoryMediaID, coupleID: coupleID, local: local, width: width,
            height: height, durationMs: durationMs, accessibilityText: text,
            reserveOperation: reserveOperation.madeAgain(), finalizeOperation: finalizeOperation.madeAgain(),
            motion: motion.map { clip in
                Motion(
                    mediaAssetID: UUID(), fileName: clip.fileName, width: clip.width, height: clip.height,
                    durationMs: clip.durationMs, reserveOperation: clip.reserveOperation.madeAgain(),
                    finalizeOperation: clip.finalizeOperation.madeAgain()
                )
            }
        )
    }
}

extension MemoryMediaSnapshot {
    fileprivate nonisolated func uploading(_ upload: MemoryQueuedUpload) -> Self {
        Self(
            memoryMediaID: memoryMediaID, mediaAssetID: upload.mediaAssetID, ownerUserID: ownerUserID, kind: kind,
            durationMs: durationMs, motionAssetID: motionAssetID == nil ? nil : upload.motion?.mediaAssetID,
            sortOrder: sortOrder, deletedAt: deletedAt, moderationStatus: moderationStatus,
            assetDeletedAt: assetDeletedAt, assetModerationStatus: assetModerationStatus,
            assetStorageDeleteStatus: assetStorageDeleteStatus, updatedAt: updatedAt,
            accessibilityText: upload.accessibilityText
        )
    }
}

extension SyncClientOperation {
    fileprivate nonisolated func madeAgain() -> Self {
        Self(clientID: clientID, clientSequence: clientSequence)
    }

    /// Another operation that is sent when this one would have been.
    fileprivate nonisolated func inTheSamePlace() -> Self {
        Self(clientID: clientID, clientSequence: clientSequence, localCreatedAt: localCreatedAt)
    }
}
