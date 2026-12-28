import Foundation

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
        ownerUserID: UUID, memoryID: UUID, privacyToken: LocalPrivacyWriteGuard.Token
    ) async throws {
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        var unchanged: Set<UUID> = []
        for write in try await MemoryPendingOperationRefresh.refusedWrites(
            on: memoryID, owner: ownerUserID, in: pendingOperationStore
        ) {
            let record = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
            let isUploadGone = write.lastError.flatMap(MemoryRefusal.init(rawValue:)) == .upload
            if try await !resend(write, record, renewing: isUploadGone, privacyToken: privacyToken) {
                unchanged.insert(write.operation.id)
            }
        }
        try await pendingOperationStore.requeue(unchanged)
    }

    /// The server no longer has an upload of a write that is sending, such as after more than a week offline.
    /// The phone still has the photo, so it goes up under new ids without a word. Returns false when that has
    /// been tried, or when the person deleted the memory, because the write is then refused like any other.
    func renewUploads(of write: PendingSyncOperationSnapshot) async throws -> Bool {
        // A renewed upload is newer than its write, which keeps its place in line.
        let isFirstTime = MemoryQueuedUploads.uploads(in: write).contains {
            $0.reserveOperation.localCreatedAt <= write.operation.localCreatedAt
        }
        guard isFirstTime, let memoryID = write.requestData.flatMap(MemoryPendingOperationRefresh.memoryID(in:))
        else { return false }
        let token = LocalPrivacyWriteGuard.shared.ownWorkToken(ownerUserID: write.ownerUserID)
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        guard let record = try await memoryStore.load(ownerUserID: write.ownerUserID, memoryID: memoryID),
              record.snapshot.isVisible, record.syncStatus != .pendingDelete, !record.snapshot.isUnavailable
        else { return false }
        return try await resend(write, record, renewing: true, privacyToken: token)
    }

    /// Sends a new memory that has no photo left and no note with what the person added to it since. Returns
    /// false when they added nothing, or when something is left of the memory itself.
    func refill(_ write: PendingSyncOperationSnapshot) async throws -> Bool {
        let queued = try JSONDecoder()
            .decodeQueuedPayload(CreateMemoryOperationPayload.self, from: write.requestData ?? Data())
        let token = LocalPrivacyWriteGuard.shared.ownWorkToken(ownerUserID: write.ownerUserID)
        await MemoryWriteLock.shared.take([queued.memoryID])
        defer { MemoryWriteLock.shared.release([queued.memoryID]) }
        guard let record = try await memoryStore.load(ownerUserID: write.ownerUserID, memoryID: queued.memoryID),
              record.snapshot.isVisible, record.syncStatus != .pendingDelete,
              try await queued.without(removedPhotos(from: record)).isEmpty
        else { return false }
        return try await resendMemory(write, record, renewing: false, privacyToken: token)
    }

    /// The photos the person removed from the memory. After a new key the memory on the phone can lack one
    /// they removed, and also one that waits. So a photo that is only missing is not removed.
    private func removedPhotos(from record: MemoryRecord) async throws -> Set<UUID> {
        try await MemoryPendingOperationRefresh
            .removedPhotoIDs(record.snapshot.ownerUserID, in: pendingOperationStore)
            .union(record.snapshot.media.filter { !$0.isVisible }.map(\.memoryMediaID))
    }

    /// Returns false when the write can go as it is.
    private func resend(
        _ write: PendingSyncOperationSnapshot, _ record: MemoryRecord, renewing: Bool,
        privacyToken: LocalPrivacyWriteGuard.Token
    ) async throws -> Bool {
        switch write.operationKind {
        case .createMemory:
            try await resendMemory(write, record, renewing: renewing, privacyToken: privacyToken)
        case .attachMemoryMedia:
            try await resendPhotos(write, record, renewing: renewing, privacyToken: privacyToken)
        default:
            false
        }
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
        _ write: PendingSyncOperationSnapshot, _ record: MemoryRecord, renewing: Bool,
        privacyToken: LocalPrivacyWriteGuard.Token
    ) async throws -> Bool {
        let decoder = JSONDecoder()
        let queued = try decoder.decodeQueuedPayload(
            CreateMemoryOperationPayload.self, from: write.requestData ?? Data()
        )
        let removed = try await removedPhotos(from: record)
        let behind = try await MemoryPendingOperationRefresh.writesBehind(
            queued.memoryID, owner: write.ownerUserID, in: pendingOperationStore
        )
        var memory = queued.without(removed)
        let added = memory.isEmpty ? memory.takePhotos(from: behind, without: removed) : nil
        var photos = PhotosToResend(memory.uploads, of: memory.optimisticMedia, in: record)
        photos.replaced += [added].compactMap(\.self)
        for change in behind {
            guard let data = change.requestData else { continue }
            switch change.operationKind {
            case .updateMemory:
                let edit = try decoder.decodeQueuedPayload(UpdateMemoryOperationPayload.self, from: data)
                (memory.title, memory.memoryDate) = (edit.title, edit.memoryDate)
                photos.take(edit, change, sendsWords: true)
            // The memory of a call goes up with photos only, so its place and note stay in line behind it.
            case .setMemoryPlace where queued.callID == nil:
                memory.place = try decoder.decodeQueuedPayload(SetMemoryPlaceOperationPayload.self, from: data).place
                photos.replaced.append(change)
            case .upsertMemoryNote where queued.callID == nil:
                memory.noteBody = try decoder
                    .decodeQueuedPayload(UpsertMemoryNoteOperationPayload.self, from: data).body
                photos.replaced.append(change)
            default:
                continue
            }
        }
        photos.renew(all: renewing, for: write)
        memory.uploads = photos.uploads
        memory.optimisticMedia = photos.shown(memory.optimisticMedia)
        memory.mediaAssetIDs = memory.optimisticMedia.map(\.mediaAssetID)
        guard !memory.isEmpty, memory != queued || !photos.missing.isEmpty else { return false }
        try await resend(memory, .createMemory, photos, write, record, privacyToken: privacyToken)
        return true
    }

    /// Returns false when the photos can go as they are.
    private func resendPhotos(
        _ write: PendingSyncOperationSnapshot, _ record: MemoryRecord, renewing: Bool,
        privacyToken: LocalPrivacyWriteGuard.Token
    ) async throws -> Bool {
        let decoder = JSONDecoder()
        let queued = try decoder.decodeQueuedPayload(
            AttachMemoryMediaOperationPayload.self, from: write.requestData ?? Data()
        )
        let refresh = MemoryPendingOperationRefresh.self
        let owner = write.ownerUserID
        var attach = queued.without(try await removedPhotos(from: record))
        guard !attach.optimisticMedia.isEmpty else {
            // A write that is being sent leaves the photos out by itself.
            guard write.status == .refused else { return false }
            try await refresh.discard([write], in: pendingOperationStore, encryption: encryption)
            return true
        }
        var photos = PhotosToResend(attach.uploads, of: attach.optimisticMedia, in: record)
        let edits = try await pendingOperationStore.inFlightOperations(ownerUserID: owner, kind: .updateMemory)
            + pendingOperationStore.refusedOperations(ownerUserID: owner, kind: .updateMemory)
        for change in edits.sorted(by: { $0.isOlder(than: $1) }) {
            guard let data = change.requestData, refresh.memoryID(in: data) == queued.memoryID else { continue }
            let edit = try decoder.decodeQueuedPayload(UpdateMemoryOperationPayload.self, from: data)
            photos.take(edit, change, sendsWords: false)
        }
        photos.renew(all: renewing, for: write)
        attach.uploads = photos.uploads
        attach.optimisticMedia = photos.shown(attach.optimisticMedia)
        attach.mediaAssetIDs = attach.optimisticMedia.map(\.mediaAssetID)
        guard attach != queued || !photos.missing.isEmpty else { return false }
        try await resend(attach, .attachMemoryMedia, photos, write, record, privacyToken: privacyToken)
        return true
    }

    // swiftlint:disable function_parameter_count
    /// Saves the memory as it looks now and the write that sends it, in place of the ones it takes over.
    private func resend(
        _ payload: some Encodable, _ kind: SyncPendingOperationKind, _ photos: PhotosToResend,
        _ write: PendingSyncOperationSnapshot, _ record: MemoryRecord,
        privacyToken: LocalPrivacyWriteGuard.Token
    ) async throws {
    // swiftlint:enable function_parameter_count
        let owner = write.ownerUserID
        for upload in photos.toCache { await cache(upload, ownerUserID: owner, token: privacyToken) }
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
        request.replacing = Set(photos.replaced.map(\.operation.id) + [write.operation.id])
        let media = photos.shown((record.snapshot.media + photos.missing).sortedForMemoryDisplay())
        let now = SyncClientOperation(
            id: operation.id, clientID: operation.clientID, clientSequence: operation.clientSequence
        )
        let next = self.record(
            from: record, operation: now, syncStatus: .dirty,
            visibleMemoryMediaIDs: media.filter(\.isVisible).map(\.memoryMediaID),
            visibleMediaAssetIDs: media.filter(\.isVisible).map(\.mediaAssetID), media: media
        )
        try await memoryStore.saveLocal(next, sending: [request], in: pendingOperationStore)
        let replaced = photos.replaced + [write]
        let sent = Set(photos.uploads.map(\.memoryMediaID))
        MemoryQueuedUploads.deleteFiles(
            of: replaced.flatMap(MemoryQueuedUploads.uploads(in:)).filter { !sent.contains($0.memoryMediaID) }
        )
        encryption.forgetSealedCopies(of: replaced, keeping: photos.uploads)
    }

    /// Puts a photo or video that gets a new id into the caches, so the memory shows it before it uploads.
    private func cache(
        _ upload: MemoryQueuedUpload, ownerUserID: UUID, token: LocalPrivacyWriteGuard.Token
    ) async {
        let videos = VideoFileCache.shared
        let generation = await videos?.privacyGeneration ?? 0
        guard LocalPrivacyWriteGuard.shared.isCurrent(token) else { return }
        let context = MediaReadContext(.memory, parentID: upload.memoryMediaID, authorID: ownerUserID)
        if case let .photo(data, _, _) = upload.local {
            await imageCache.cacheImageData(data, for: upload.mediaAssetID, context: context)
        }
        if let file = upload.videoFileURL {
            await videos?.store(file, for: upload.mediaAssetID, context: context, privacyGeneration: generation)
        }
        if let motion = upload.motion {
            await videos?.store(
                motion.fileURL, for: motion.mediaAssetID, context: context, privacyGeneration: generation
            )
        }
    }
}

/// The photos and videos of a refused write, as they go up the next time.
private nonisolated struct PhotosToResend {
    /// The server deletes an upload that nothing has used for seven days.
    private static let uploadLifetime: TimeInterval = 6 * 24 * 3_600

    private(set) var uploads: [MemoryQueuedUpload]
    /// Photos that wait and that the memory on the phone lacks. They go back into it.
    let missing: [MemoryMediaSnapshot]
    /// The photos the caches may not have under the ids they upload under, by their memory media ids.
    private var uncached: Set<UUID>
    /// Queued changes that go up with the refused write now.
    var replaced: [PendingSyncOperationSnapshot] = []
    /// What is left of a replaced edit.
    private(set) var leftEdits: [(operation: SyncClientOperation, payload: UpdateMemoryOperationPayload)] = []
    /// What the photos' descriptions are now. An edit that described one can have gone up without it.
    private let descriptions: [UUID: String]

    init(_ uploads: [MemoryQueuedUpload], of queued: [MemoryMediaSnapshot], in record: MemoryRecord) {
        self.uploads = uploads
        let known = Set(record.snapshot.media.map(\.memoryMediaID))
        missing = queued.filter { !known.contains($0.memoryMediaID) }
        uncached = Set(missing.map(\.memoryMediaID))
        descriptions = Dictionary(
            record.snapshot.media.compactMap { photo in photo.accessibilityText.map { (photo.mediaAssetID, $0) } },
            uniquingKeysWith: { $1 }
        )
    }

    /// Takes the descriptions of these photos out of a queued edit, because they go up with the photos.
    /// `sendsWords` says that the refused write also sends the edit's title and date.
    mutating func take(
        _ edit: UpdateMemoryOperationPayload, _ write: PendingSyncOperationSnapshot, sendsWords: Bool
    ) {
        let assetIDs = Set(uploads.map(\.mediaAssetID))
        guard sendsWords || edit.photoDescriptions.contains(where: { assetIDs.contains($0.mediaAssetID) })
        else { return }
        replaced.append(write)
        let left = edit.describing(edit.photoDescriptions.filter { !assetIDs.contains($0.mediaAssetID) })
        let hasWords = left.title != left.baseTitle || left.memoryDate != left.baseMemoryDate
        guard !left.photoDescriptions.isEmpty || (hasWords && !sendsWords) else { return }
        leftEdits.append((write.operation.inTheSamePlace(), left))
    }

    /// Gives an upload new ids when the server no longer has it, which `all` says about every one, or when
    /// its description changed. The description is sealed for the upload's operation, like every other text.
    mutating func renew(all: Bool, for write: PendingSyncOperationSnapshot) {
        let cutoff = Date().addingTimeInterval(-Self.uploadLifetime)
        uploads = uploads.map { upload in
            let text = descriptions[upload.mediaAssetID] ?? upload.accessibilityText
            guard all || upload.reserveOperation.localCreatedAt < cutoff || text != upload.accessibilityText
            else { return upload }
            // Newer than its write even when the phone's clock went back, or `renewUploads` would never end.
            let date = max(Date(), write.operation.localCreatedAt.addingTimeInterval(1))
            uncached.insert(upload.memoryMediaID)
            return upload.withNewIDs(describedAs: text, at: date)
        }
    }

    var toCache: [MemoryQueuedUpload] { uploads.filter { uncached.contains($0.memoryMediaID) } }

    /// The memory's photos with the ids they upload under.
    func shown(_ media: [MemoryMediaSnapshot]) -> [MemoryMediaSnapshot] {
        let byID = Dictionary(uploads.map { ($0.memoryMediaID, $0) }, uniquingKeysWith: { $1 })
        return media.map { item in byID[item.memoryMediaID].map(item.uploading) ?? item }
    }
}

extension CreateMemoryOperationPayload {
    /// Takes the photos of the first queued add that has any left. Returns the add.
    fileprivate nonisolated mutating func takePhotos(
        from writes: [PendingSyncOperationSnapshot], without removed: Set<UUID>
    ) -> PendingSyncOperationSnapshot? {
        for write in writes where write.operationKind == .attachMemoryMedia {
            guard let data = write.requestData,
                  let add = try? JSONDecoder().decode(AttachMemoryMediaOperationPayload.self, from: data)
                    .without(removed), !add.optimisticMedia.isEmpty else { continue }
            (optimisticMedia, mediaAssetIDs, uploads) = (add.optimisticMedia, add.mediaAssetIDs, add.uploads)
            return write
        }
        return nil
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
    fileprivate nonisolated func withNewIDs(describedAs text: String, at date: Date) -> Self {
        Self(
            mediaAssetID: UUID(), memoryMediaID: memoryMediaID, coupleID: coupleID, local: local, width: width,
            height: height, durationMs: durationMs, accessibilityText: text,
            reserveOperation: reserveOperation.madeAgain(at: date),
            finalizeOperation: finalizeOperation.madeAgain(at: date),
            motion: motion.map { clip in
                Motion(
                    mediaAssetID: UUID(), fileName: clip.fileName, width: clip.width, height: clip.height,
                    durationMs: clip.durationMs, reserveOperation: clip.reserveOperation.madeAgain(at: date),
                    finalizeOperation: clip.finalizeOperation.madeAgain(at: date)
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
    fileprivate nonisolated func madeAgain(at date: Date) -> Self {
        Self(clientID: clientID, clientSequence: clientSequence, localCreatedAt: date)
    }

    /// Another operation that is sent when this one would have been.
    nonisolated func inTheSamePlace() -> Self {
        Self(clientID: clientID, clientSequence: clientSequence, localCreatedAt: localCreatedAt)
    }
}
