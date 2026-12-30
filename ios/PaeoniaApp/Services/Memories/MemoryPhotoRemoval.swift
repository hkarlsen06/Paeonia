import Foundation

/// A queued write that sends photos and videos, alone or with their new memory.
nonisolated protocol MemoryPhotosPayload: Codable, Equatable, Sendable {
    var mediaAssetIDs: [UUID] { get set }
    var optimisticMedia: [MemoryMediaSnapshot] { get set }
    var uploads: [MemoryQueuedUpload] { get set }
}

extension CreateMemoryOperationPayload: MemoryPhotosPayload {
    /// The server refuses a memory with no photo and no note.
    nonisolated var isEmpty: Bool { optimisticMedia.isEmpty && noteBody == nil }
}

extension AttachMemoryMediaOperationPayload: MemoryPhotosPayload {}

nonisolated extension MemoryPhotosPayload {
    /// The same write without the photos the person removed after they queued it: the ones in `removed`,
    /// and the ones the write remembers itself.
    func without(_ removed: Set<UUID> = []) -> Self {
        let gone = removed.union(optimisticMedia.filter { $0.deletedAt != nil }.map(\.memoryMediaID))
        guard optimisticMedia.contains(where: { gone.contains($0.memoryMediaID) }) else { return self }
        var left = self
        left.optimisticMedia.removeAll { gone.contains($0.memoryMediaID) }
        left.mediaAssetIDs = left.optimisticMedia.map(\.mediaAssetID)
        left.uploads.removeAll { gone.contains($0.memoryMediaID) }
        return left
    }

    /// The same write, remembering that the person removed the photo. It still names the photo, because a
    /// try whose answer was lost can only be repeated word for word.
    func remembering(removalOf photo: UUID, at date: Date) -> Self {
        var next = self
        next.optimisticMedia = optimisticMedia.map { item in
            item.memoryMediaID == photo && item.deletedAt == nil ? item.removed(at: date) : item
        }
        return next
    }
}

/// What removing a photo does to the queued writes that name it. The memory on the phone can forget the
/// removal, such as after a new key, and the queued removal is gone once it is done. So the writes remember.
private nonisolated struct PhotoRemoval {
    let photo: UUID
    let date: Date
    /// The new data of the writes that stay in line.
    private(set) var changed: [UUID: Data] = [:]
    /// Refused writes that have nothing left to send.
    private(set) var emptied: [PendingSyncOperationSnapshot] = []
    /// What refused writes would have sent of the photo.
    private(set) var uploads: [MemoryQueuedUpload] = []

    init(of photo: UUID, at date: Date) { (self.photo, self.date) = (photo, date) }

    /// The server answered a refused write, so it has nothing that a repeat must match, and the photo leaves
    /// the write. Any other write may have arrived, or be on its way now, so it only remembers the removal.
    mutating func take(_ write: PendingSyncOperationSnapshot) throws {
        switch write.operationKind {
        case .createMemory: try take(write, CreateMemoryOperationPayload.self)
        case .attachMemoryMedia: try take(write, AttachMemoryMediaOperationPayload.self)
        default: return
        }
    }

    private mutating func take<Payload: MemoryPhotosPayload>(
        _ write: PendingSyncOperationSnapshot, _: Payload.Type
    ) throws {
        // Nobody can send a write that can't be read.
        guard let payload = write.requestData.flatMap({ try? JSONDecoder().decode(Payload.self, from: $0) }),
              payload.optimisticMedia.contains(where: { $0.memoryMediaID == photo }) else { return }
        let isRefused = write.status == .refused
        let next = isRefused ? payload.without([photo]) : payload.remembering(removalOf: photo, at: date)
        guard next != payload else { return }
        if isRefused {
            let left = Set(next.uploads.map(\.memoryMediaID))
            uploads += payload.uploads.filter { !left.contains($0.memoryMediaID) }
        }
        if next.optimisticMedia.isEmpty, write.operationKind == .attachMemoryMedia {
            emptied.append(write)
        } else {
            changed[write.operation.id] = try JSONEncoder().encode(next)
        }
    }
}

// This mirrors `MemoryDataServicing`, which mirrors the backend functions' arguments.
extension MemoryDataService {
    func removeMemoryMedia(
        ownerUserID: UUID,
        memoryID: UUID,
        memoryMediaID: UUID,
        operation: SyncClientOperation
    ) async throws -> MemoryRecord {
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        let existing = try await requireMemory(ownerUserID: ownerUserID, memoryID: memoryID)
        let payload = RemoveMemoryMediaOperationPayload(
            memoryID: memoryID,
            memoryMediaID: memoryMediaID
        )
        let media = existing.snapshot.media.map { item in
            item.memoryMediaID == memoryMediaID ? item.removed(at: operation.localCreatedAt) : item
        }
        let next = record(
            from: existing,
            operation: operation,
            syncStatus: .dirty,
            visibleMemoryMediaIDs: media.filter(\.isVisible).map(\.memoryMediaID),
            visibleMediaAssetIDs: media.filter(\.isVisible).map(\.mediaAssetID),
            media: media
        )
        let removal = try await removal(of: memoryMediaID, ownerUserID: ownerUserID, at: operation.localCreatedAt)
        var request = try request(
            ownerUserID: ownerUserID,
            operation: operation,
            kind: .removeMemoryMedia,
            scope: "memory-media:\(memoryMediaID.uuidString.lowercased())",
            payload: payload
        )
        request.changing = removal.changed
        request.replacing = Set(removal.emptied.map(\.operation.id))
        try await pendingOperationStore.enqueue(request)
        forgetFiles(of: removal)
        try await cacheQueuedRecord(next)
        return next
    }

    /// The server has no such photo now, and the removal is about to leave the queue. A write the server
    /// refused after the person removed the photo, or one from an earlier build, can still name it.
    func finishRemoval(_ payload: RemoveMemoryMediaOperationPayload, ownerUserID: UUID) async throws {
        await MemoryWriteLock.shared.take([payload.memoryID])
        defer { MemoryWriteLock.shared.release([payload.memoryID]) }
        let removal = try await removal(of: payload.memoryMediaID, ownerUserID: ownerUserID, at: Date())
        guard !removal.changed.isEmpty || !removal.emptied.isEmpty else { return }
        try await pendingOperationStore.rewrite(
            removal.changed, discarding: Set(removal.emptied.map(\.operation.id))
        )
        forgetFiles(of: removal)
    }

    /// What the removal does to the photo's queued writes. The person can have sent the photo to a memory that
    /// has joined another since, so this reads all of them.
    private func removal(of photo: UUID, ownerUserID: UUID, at date: Date) async throws -> PhotoRemoval {
        var removal = PhotoRemoval(of: photo, at: date)
        for kind in [SyncPendingOperationKind.createMemory, .attachMemoryMedia] {
            for write in try await MemoryPendingOperationRefresh.unfinished(
                kind, owner: ownerUserID, in: pendingOperationStore
            ) {
                try removal.take(write)
            }
        }
        return removal
    }

    private func forgetFiles(of removal: PhotoRemoval) {
        MemoryQueuedUploads.deleteFiles(of: removal.uploads)
        encryption.forgetSealedCopies(of: removal.uploads)
        encryption.forgetSealedCopies(of: removal.emptied)
    }
}

nonisolated extension RemoveMemoryMediaPendingOperationHandler {
    /// The server has nothing to remove while the photo is on its way for the first time. The write that sends it
    /// leaves it out in the end.
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        let refresh = MemoryPendingOperationRefresh.self
        guard let photo = refresh.removedPhotoID(operation),
              let adding = try await refresh.pendingAdd(of: photo, operation, context: context) else { return false }
        return adding.holdsRemovalsBack
    }
}

private nonisolated extension PendingSyncOperationSnapshot {
    /// Its files are on their way for the first time.
    var holdsRemovalsBack: Bool { lastFailureKind == .uploading && !hasBeenAttempted }
}

nonisolated extension MemoryUploadHandling {
    /// Without the photos and films that the person removed. A try that is running goes to its end all the same,
    /// because its answer says whether the partner can have seen them. The queue asks in every run, and reading a write
    /// with many photos takes a while, so this only does it when the person can have removed one.
    func neededFiles( // swiftlint:disable:next discouraged_optional_collection
        of operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async -> Set<UUID>? {
        let (refresh, owner) = (MemoryPendingOperationRefresh.self, operation.ownerUserID)
        // Every version ends the scope of these writes with the memory's ID.
        guard let memoryID = UUID(uuidString: String(operation.idempotencyScope.suffix(36))),
              let removed = try? await refresh.removedPhotoIDs(owner, in: context.pendingOperationStore) else {
            return nil
        }
        if (try? await isDeleted(memoryID, owner: owner, context: context)) == true { return [] }
        guard !removed.isEmpty || !operation.holdsRemovalsBack else { return nil }
        return Set(MemoryQueuedUploads.uploads(in: operation, without: removed).flatMap(\.assetIDs))
    }
}

nonisolated extension AttachMemoryMediaPendingOperationHandler {
    func isDeleted(_ memoryID: UUID, owner: UUID, context _: SyncContext) async throws -> Bool {
        try await memoryStore.load(ownerUserID: owner, memoryID: memoryID)?.snapshot.deletedAt != nil
    }
}

extension MemoryPendingOperationRefresh {
    /// The photos the person removed whose removal is not done. One that stopped without an answer counts
    /// too, because the person still removed the photo.
    nonisolated static func removedPhotoIDs(
        _ ownerUserID: UUID, in store: any PendingSyncOperationPersisting
    ) async throws -> Set<UUID> {
        Set(try await unfinished(.removeMemoryMedia, owner: ownerUserID, in: store).compactMap(removedPhotoID))
    }

    nonisolated static func removedPhotoID(_ removal: PendingSyncOperationSnapshot) -> UUID? {
        removal.requestData.flatMap {
            try? JSONDecoder().decode(RemoveMemoryMediaOperationPayload.self, from: $0).memoryMediaID
        }
    }

    /// Every write of a kind that is not over, also a refused one and one that stopped without an answer.
    nonisolated static func unfinished(
        _ kind: SyncPendingOperationKind, owner: UUID, in store: any PendingSyncOperationPersisting
    ) async throws -> [PendingSyncOperationSnapshot] {
        if let all = try await store.operationsForMediaRetention(ownerUserID: owner, kind: kind) { return all }
        return try await store.inFlightOperations(ownerUserID: owner, kind: kind)
    }

    /// The server looks for the photo before anything else. No memory has it, or only one that is deleted.
    nonisolated static func isMissingPhoto(_ error: any Error) -> Bool {
        guard case let PaeoniaConvexError.server(_, message) = error else { return false }
        return message == "memory media is not removable" || message == "active entitled memory access is required"
    }
}
