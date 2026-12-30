import Foundation

/// Why the server will never take a queued memory write as it is. The queue keeps it as the
/// write's `lastError`, and "Try again" reads it (`MemoryDataService.sendAgain`).
nonisolated enum MemoryRefusal: String, Error, Sendable {
    /// A check on the server, such as too many photos in one memory.
    case check = "The server refused the memory"
    /// An upload the server did not take, or no longer has. It deletes one that nothing has used for a week.
    case upload = "The server does not have an upload of the memory"

    /// Nil when the same write may still get through, such as after a lost connection, too many
    /// requests, a missing key or a subscription that ended.
    init?(_ error: any Error) {
        if let refusal = error as? Self {
            self = refusal
            return
        }
        guard case let PaeoniaConvexError.server(code, message) = error else { return nil }
        let uploadIsGone = ["media upload reservation is not available", "media asset is not available"]
        if uploadIsGone.contains(message) {
            self = .upload
        } else if code == "23514" {
            let isUpload = ["asset", "upload", "byte size", "mime type"].contains(where: message.contains)
            self = isUpload ? .upload : .check
        } else {
            return nil
        }
    }
}

/// One of the files doesn't get through. So the server can't have the write either, and nobody has to ask it.
nonisolated struct MemoryFileDidNotArrive: Error {}

/// A change to a memory. While the server doesn't have the memory, or photos that the person added before the
/// change, it stays in line behind them.
nonisolated protocol MemoryChangeHandling: PendingSyncOperationHandling {}

nonisolated extension MemoryChangeHandling {
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        guard let memoryID = operation.requestData.flatMap(MemoryPendingOperationRefresh.memoryID(in:)) else {
            return false
        }
        let (refresh, store) = (MemoryPendingOperationRefresh.self, context.pendingOperationStore)
        if try await refresh.isRefused(memoryID, owner: operation.ownerUserID, in: store) { return true }
        return try await refresh.isBehind([.createMemory, .attachMemoryMedia], operation, on: memoryID, in: store)
    }
}

/// A write that sends photos and videos before it names them.
nonisolated protocol MemoryUploadHandling: PendingSyncOperationHandling {
    var memoryStore: any MemoryRecordPersisting { get }
    var imageCache: any MemoryMediaImageCacheWriting { get }
    var encryption: PaeoniaEncryption { get }
    /// The person deleted the memory, and this write has not gone.
    func isDeleted(_ memoryID: UUID, owner: UUID, context: SyncContext) async throws -> Bool
}

nonisolated extension MemoryUploadHandling {
    nonisolated var sendsFilesInBackground: Bool { true }

    /// Whether the write goes again with new uploads, in place of ones the server no longer has.
    func renewsUploads(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        try await dataService(in: context).renewUploads(of: operation)
    }

    func dataService(in context: SyncContext) -> MemoryDataService {
        MemoryDataService(
            memoryStore: memoryStore, pendingOperationStore: context.pendingOperationStore,
            encryption: encryption, imageCache: imageCache
        )
    }

    // swiftlint:disable:next async_without_await
    func didRecordSuccess(of operation: PendingSyncOperationSnapshot) async {
        MemoryQueuedUploads.deleteFiles(of: MemoryQueuedUploads.uploads(in: operation))
        // The write names every photo it ever had, also one the person removed after it was sealed.
        encryption.forgetSealedCopies(of: [operation])
    }

    func timeLimit(for operation: PendingSyncOperationSnapshot) -> Duration? {
        MemoryQueuedUploads.timeLimit(for: MemoryQueuedUploads.uploads(in: operation))
    }
}

extension MemoryPendingOperationRefresh {
    /// Sends the photos and videos of a memory, except one the person removes before its turn. The server
    /// refuses a repeated upload whose sealed bytes are not the ones it has, such as after this phone lost
    /// its copies. That says nothing about the write that names the upload, and only new ids help.
    ///
    /// When iOS sends the files, as many as there is room for start before this throws `UploadUnderway`. The next
    /// ones start when those have arrived. The app starts and finishes photos three at a time, because iOS wakes it
    /// for seconds. A film waits for the ones before it, so the room it takes is counted before the next one.
    nonisolated static func send(
        _ uploads: [MemoryQueuedUpload], with uploader: (any MemoryMediaUploading)?,
        for operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws {
        let errand = UploadErrands.current
        let hasBeenCut = operation.timedOutAttempts > 0
        let isUnderway = try await withThrowingTaskGroup(of: Bool.self) { group in
            var (isFull, isUnderway, starting) = (false, false, 0)
            func wait(until count: Int) async throws {
                while starting > count, let started = try await group.next() {
                    isUnderway = isUnderway || started
                    starting -= 1
                }
            }
            for upload in uploads {
                try await wait(until: errand == nil || upload.videoFileURL != nil ? 0 : 2)
                let removed = try await removedPhotoIDs(operation.ownerUserID, in: context.pendingOperationStore)
                guard !removed.contains(upload.memoryMediaID) else { continue }
                if let errand, !errand.hasArrived(upload.mediaAssetID) {
                    if !isFull, !errand.hasRoom(afterCut: hasBeenCut, besides: starting) {
                        try await wait(until: 0)
                        isFull = !errand.hasRoom(afterCut: hasBeenCut, besides: 0)
                    }
                    guard !isFull else {
                        isUnderway = true
                        continue
                    }
                }
                group.addTask { try await isUnderwayAfterSending(upload, with: uploader) }
                starting += 1
            }
            try await wait(until: 0)
            return isUnderway
        }
        if isUnderway { throw UploadUnderway() }
    }

    private nonisolated static func isUnderwayAfterSending(
        _ upload: MemoryQueuedUpload, with uploader: (any MemoryMediaUploading)?
    ) async throws -> Bool {
        do {
            try await MemoryQueuedUploads.send([upload], with: uploader)
            return false
        } catch is UploadUnderway {
            return true
        } catch let cut as UploadCutShort where cut.isLast {
            // The queue never gives up on a memory by itself, and this file doesn't get through.
            throw MemoryFileDidNotArrive()
        } catch where isReplayOfRebasedWrite(error) {
            throw MemoryRefusal.upload
        }
    }

    /// Whether the files of an earlier write of these kinds to the memory are still on their way. Until that write
    /// has gone, the server has nothing for `operation` to change.
    nonisolated static func isBehind(
        _ kinds: [SyncPendingOperationKind], _ operation: PendingSyncOperationSnapshot, on memoryID: UUID,
        in store: any PendingSyncOperationPersisting
    ) async throws -> Bool {
        for kind in kinds {
            let writes = try await store.inFlightOperations(ownerUserID: operation.ownerUserID, kind: kind)
            if writes.contains(where: {
                [.uploading, .cutShort].contains($0.lastFailureKind) && $0.goes(before: operation)
                    && $0.requestData.flatMap(self.memoryID(in:)) == memoryID
            }) { return true }
        }
        return false
    }

    /// The writes to a memory that the server refused, in the order the person made them.
    nonisolated static func refusedWrites(
        on memoryID: UUID, owner: UUID, kinds: [SyncPendingOperationKind] = memoryWriteKinds,
        in pendingStore: any PendingSyncOperationPersisting
    ) async throws -> [PendingSyncOperationSnapshot] {
        var refused: [PendingSyncOperationSnapshot] = []
        for kind in kinds {
            refused += try await pendingStore.refusedOperations(ownerUserID: owner, kind: kind)
                .filter { $0.requestData.flatMap(self.memoryID(in:)) == memoryID }
        }
        return refused.sorted { $0.isOlder(than: $1) }
    }

    /// Whether the server refused the new memory itself, so it has no memory to change or comment on.
    nonisolated static func isRefused(
        _ memoryID: UUID, owner: UUID, in pendingStore: any PendingSyncOperationPersisting
    ) async throws -> Bool {
        try await !refusedWrites(on: memoryID, owner: owner, kinds: [.createMemory], in: pendingStore).isEmpty
    }

    /// The changes and comments in line behind a new memory.
    nonisolated static func writesBehind(
        _ memoryID: UUID, owner: UUID, in pendingStore: any PendingSyncOperationPersisting
    ) async throws -> [PendingSyncOperationSnapshot] {
        var behind: [PendingSyncOperationSnapshot] = []
        for kind in memoryWriteKinds where kind != .createMemory {
            behind += try await pendingStore.inFlightOperations(ownerUserID: owner, kind: kind)
                .filter { $0.requestData.flatMap(self.memoryID(in:)) == memoryID }
        }
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage] {
            behind += try await pendingStore.inFlightOperations(ownerUserID: owner, kind: kind)
                .filter { $0.commentedMemoryID == memoryID }
        }
        return behind
    }

    /// Ends the tries of a new memory the server refused. What waits behind it goes back in line, because
    /// a retry date that has passed would start one empty run after another while it waits.
    nonisolated static func refuseNewMemory(
        _ memoryID: UUID, _ refusal: MemoryRefusal, _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        let store = context.pendingOperationStore
        let behind = try await writesBehind(memoryID, owner: operation.ownerUserID, in: store)
        try await store.requeue(Set(behind.map(\.operation.id)))
        return .refused(refusal.rawValue)
    }

    /// The person deleted a memory the server refused. The server never had it, so this phone's copy, its
    /// queued changes and its files go without asking the server. Returns false for any other memory.
    nonisolated static func discardRefusedMemory(
        _ memoryID: UUID, owner: UUID, memoryStore: any MemoryRecordPersisting, context: SyncContext
    ) async throws -> Bool {
        let pendingStore = context.pendingOperationStore
        await MemoryWriteLock.shared.take([memoryID])
        defer { MemoryWriteLock.shared.release([memoryID]) }
        guard try await isRefused(memoryID, owner: owner, in: pendingStore) else { return false }
        let writes = try await refusedWrites(on: memoryID, owner: owner, in: pendingStore)
            + writesBehind(memoryID, owner: owner, in: pendingStore).filter { $0.commentedMemoryID == nil }
        // The refused memory leaves the queue last, so a crash before that runs this again.
        try await memoryStore.remove(ownerUserID: owner, memoryID: memoryID)
        try await discard(writes, in: pendingStore, encryption: context.encryption)
        return true
    }

    /// Drops refused writes nobody can send any more, with their files and sealed copies.
    nonisolated static func discard(
        _ writes: [PendingSyncOperationSnapshot], in pendingStore: any PendingSyncOperationPersisting,
        encryption: PaeoniaEncryption
    ) async throws {
        guard !writes.isEmpty else { return }
        try await pendingStore.discard(Set(writes.map(\.operation.id)))
        MemoryQueuedUploads.deleteFiles(of: writes.flatMap(MemoryQueuedUploads.uploads(in:)))
        encryption.forgetSealedCopies(of: writes)
    }

    /// Whether a newer change that is still in line says everything a refused one did, so nothing of the
    /// refused one is left to send.
    nonisolated static func isReplaced(
        _ operation: PendingSyncOperationSnapshot, on memoryID: UUID, context: SyncContext
    ) async throws -> Bool {
        guard let kind = operation.operationKind else { return false }
        let notes: [SyncPendingOperationKind] = [.upsertMemoryNote, .deleteMemoryNote]
        var newer: [PendingSyncOperationSnapshot] = []
        for kind in notes.contains(kind) ? notes : [kind] {
            newer += try await context.pendingOperationStore
                .inFlightOperations(ownerUserID: operation.ownerUserID, kind: kind)
                .filter { $0.requestData.flatMap(self.memoryID(in:)) == memoryID && operation.isOlder(than: $0) }
        }
        guard !newer.isEmpty else { return false }
        switch kind {
        case .setMemoryPlace, .upsertMemoryNote, .deleteMemoryNote:
            return true
        case .updateMemory:
            let edits = ([operation] + newer).compactMap { write in
                write.requestData.flatMap { try? JSONDecoder().decode(UpdateMemoryOperationPayload.self, from: $0) }
            }
            return edits.first?.isReplaced(by: Array(edits.dropFirst())) == true
        default:
            return false
        }
    }
}

extension UpdateMemoryOperationPayload {
    fileprivate nonisolated func isReplaced(by newer: [Self]) -> Bool {
        guard let latest = newer.last else { return false }
        let titleStands = title != baseTitle && latest.title == title
        let dateStands = memoryDate != baseMemoryDate && latest.memoryDate == memoryDate
        let described = Set(newer.flatMap(\.photoDescriptions).map(\.mediaAssetID))
        return !titleStands && !dateStands && photoDescriptions.allSatisfy { described.contains($0.mediaAssetID) }
    }
}

extension PaeoniaEncryption {
    /// Deletes the sealed copies of writes that nobody sends any more. The uploads in `kept` go up with
    /// another write now. A copy that stays behind can only be read with this account's keys, and signing
    /// out deletes it, so a failure here stops nothing.
    nonisolated func forgetSealedCopies(
        of writes: [PendingSyncOperationSnapshot], keeping kept: [MemoryQueuedUpload] = []
    ) {
        guard !writes.isEmpty, let identity = try? requireIdentity() else { return }
        let uploads = writes.flatMap(MemoryQueuedUploads.uploads(in:)).flatMap(\.reservationIDs)
        try? forgetStopped(
            Set(writes.map(\.operation.id) + uploads), keeping: Set(kept.flatMap(\.reservationIDs)), for: identity
        )
    }
}

extension PaeoniaEncryption {
    /// Deletes the sealed copies of uploads that nobody sends any more, from a write that stays.
    nonisolated func forgetSealedCopies(of uploads: [MemoryQueuedUpload]) {
        guard !uploads.isEmpty, let identity = try? requireIdentity() else { return }
        try? forgetStopped(Set(uploads.flatMap(\.reservationIDs)), keeping: [], for: identity)
    }
}

extension MemoryQueuedUpload {
    /// The operations its photo or video, and a Live Photo's clip, are sealed under.
    fileprivate nonisolated var reservationIDs: [UUID] {
        [reserveOperation.id] + (motion.map { [$0.reserveOperation.id] } ?? [])
    }
}

extension PendingSyncOperationSnapshot {
    nonisolated func isOlder(than other: Self) -> Bool {
        let (mine, theirs) = (operation, other.operation)
        return mine.localCreatedAt == theirs.localCreatedAt
            ? mine.clientSequence < theirs.clientSequence
            : mine.localCreatedAt < theirs.localCreatedAt
    }

    /// The memory whose chat this queued message goes to.
    nonisolated var commentedMemoryID: UUID? {
        guard let requestData else { return nil }
        let subject: ThreadChatSubject? = switch operationKind {
        case .createChatThreadWithMessage:
            try? JSONDecoder().decode(CreateChatThreadPayload.self, from: requestData).subject
        case .sendThreadMessage:
            try? JSONDecoder().decode(SendChatMessagePayload.self, from: requestData).subject
        default: nil
        }
        guard case let .memory(memoryID)? = subject else { return nil }
        return memoryID
    }

    /// A comment on a memory the server doesn't have yet, or refused, has no chat to go to. So it stays in line
    /// behind it.
    nonisolated func waitsForItsMemory(in context: SyncContext) async throws -> Bool {
        let store = context.pendingOperationStore
        let refused = try await store.refusedOperations(ownerUserID: ownerUserID, kind: .createMemory)
        let waiting = try await store.inFlightOperations(ownerUserID: ownerUserID, kind: .createMemory)
        guard !refused.isEmpty || !waiting.isEmpty, let commentedMemoryID else { return false }
        let refresh = MemoryPendingOperationRefresh.self
        if try await refresh.isRefused(commentedMemoryID, owner: ownerUserID, in: store) { return true }
        let memories = Set(waiting.compactMap { $0.requestData.flatMap(refresh.memoryID(in:)) })
        if try await refresh.isMoved(self, to: commentedMemoryID, from: memories, in: store) { return true }
        return try await refresh.isBehind([.createMemory], self, on: commentedMemoryID, in: store)
    }
}
