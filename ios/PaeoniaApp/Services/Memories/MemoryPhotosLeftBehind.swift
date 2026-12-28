import Foundation

/// Up to 1.1, a photo added to a memory that then joined another one stayed behind. The join gave up on the
/// write that had the picture, and queued the photo again without it, which the server refused. The first
/// write stays on the phone for a week after that, so the picture is still there to send.
extension MemoryPendingOperationRefresh {
    /// Earlier versions stored this with the writes that a join ended, so it can't change.
    nonisolated static let joinedReason = "The memory joined the partner's memory for the visit"

    /// The writes of a kind that a join ended.
    nonisolated static func endedByJoin(
        _ kind: SyncPendingOperationKind, owner: UUID, in store: any PendingSyncOperationPersisting
    ) async throws -> [PendingSyncOperationSnapshot] {
        try await store.givenUpOperations(ownerUserID: owner, kind: kind).filter { $0.lastError == joinedReason }
    }

    /// Gives each picture to the write that has none, which then goes again under the same operation ID. So a
    /// photo that did arrive never comes twice. The joined memory must still show the photo, because these
    /// versions leave the same rows behind for one the person removed.
    nonisolated static func sendPhotosLeftBehind(
        _ owner: UUID, memoryStore: any MemoryRecordPersisting, pendingStore: any PendingSyncOperationPersisting
    ) async throws {
        let uploads = try await uploadsLeftBehind(owner, in: pendingStore)
        guard !uploads.isEmpty else { return }
        let refused = try await pendingStore.givenUpOperations(ownerUserID: owner, kind: .attachMemoryMedia)
            .filter { $0.lastError != joinedReason }
        for add in try await refused + unfinished(.attachMemoryMedia, owner: owner, in: pendingStore) {
            guard let data = add.requestData,
                  var payload = try? JSONDecoder().decode(AttachMemoryMediaOperationPayload.self, from: data),
                  payload.uploads.isEmpty else { continue }
            let photos = payload.optimisticMedia.map(\.memoryMediaID)
            payload.uploads = photos.compactMap { uploads[$0] }
            guard !photos.isEmpty, payload.uploads.count == photos.count else { continue }
            await MemoryWriteLock.shared.take([payload.memoryID])
            defer { MemoryWriteLock.shared.release([payload.memoryID]) }
            guard let joined = try await memoryStore.load(ownerUserID: owner, memoryID: payload.memoryID)?.snapshot,
                  joined.isVisible, Set(photos).isSubset(of: joined.visibleMemoryMediaIDs) else { continue }
            try await pendingStore.revive(add.operation.id, with: JSONEncoder().encode(payload))
        }
    }

    /// What can still be sent, by memory media ID. If the join ran twice, the joined memory can show a photo that
    /// the person removed from the waiting one, or deleted with it. The join ended those writes too.
    private nonisolated static func uploadsLeftBehind(
        _ owner: UUID, in store: any PendingSyncOperationPersisting
    ) async throws -> [UUID: MemoryQueuedUpload] {
        let adds = try await endedByJoin(.attachMemoryMedia, owner: owner, in: store)
        guard !adds.isEmpty else { return [:] }
        let removed = try await endedByJoin(.removeMemoryMedia, owner: owner, in: store).compactMap(removedPhotoID)
        let deleted = try await endedByJoin(.hideMemory, owner: owner, in: store)
            .compactMap { $0.requestData.flatMap(memoryID(in:)) }
        let uploads = adds.filter { add in add.requestData.flatMap(memoryID(in:)).map(deleted.contains) == false }
            .flatMap(MemoryQueuedUploads.uploads(in:))
            .filter { !removed.contains($0.memoryMediaID) && $0.isOnPhone }
        return Dictionary(uploads.map { ($0.memoryMediaID, $0) }, uniquingKeysWith: { first, _ in first })
    }
}

extension AttachMemoryMediaPendingOperationHandler {
    func rescueFinishedWrites(context: SyncContext) async throws {
        try await MemoryPendingOperationRefresh.sendPhotosLeftBehind(
            context.session.userID, memoryStore: memoryStore, pendingStore: context.pendingOperationStore
        )
    }
}

private extension MemoryQueuedUpload {
    /// A photo is in the write itself. A video is a file, which earlier versions deleted at their next launch.
    nonisolated var isOnPhone: Bool {
        videoFileURL.map { FileManager.default.fileExists(atPath: $0.path) } ?? true
    }
}
