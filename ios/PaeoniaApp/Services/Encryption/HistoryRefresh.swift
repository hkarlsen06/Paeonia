import CryptoKit
import Foundation
import SwiftData

/// Approving keys or adding a signer doesn't change a row's date.
/// Stop live feeds first and replay incremental history once per verified change.
actor HistoryRefresh {
    private static let shared = HistoryRefresh(
        container: PaeoniaLocalStore.shared.container,
        chats: .shared, stories: .shared, reactions: .shared,
        reset: { owner, couple, lost in
            try await LiveLocalPrivateContentPurger().forgetEarlierArchive(
                owner: owner, couple: couple, lostArchive: lost
            )
        }
    )

    private let container: ModelContainer
    private let chats: FileThreadChatCache
    private let stories: FileStoriesCache
    private let reactions: FileReactionsCache
    private let reset: @Sendable (UUID, UUID, Bool) async throws -> Void
    private var running = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    init(
        container: ModelContainer, chats: FileThreadChatCache, stories: FileStoriesCache, reactions: FileReactionsCache,
        reset: @escaping @Sendable (UUID, UUID, Bool) async throws -> Void = { _, _, _ in }
    ) {
        self.container = container
        self.chats = chats
        self.stories = stories
        self.reactions = reactions
        self.reset = reset
    }

    @discardableResult
    static func apply(
        owner: UUID, couple: UUID?, history: EncryptionAccessState.HistoryAccess?
    ) async throws -> Bool {
        try await shared.refresh(owner: owner, couple: couple, history: history)
    }

    func refresh(
        owner: UUID, couple: UUID?, history: EncryptionAccessState.HistoryAccess? = nil
    ) async throws -> Bool {
        guard let couple, let access = history else { return false }
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
        // Two account observations can arrive during the same file write.
        if running { await withCheckedContinuation { waiting.append($0) } }
        running = true
        defer {
            if waiting.isEmpty { running = false } else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        let scope = SyncStreamScope(kind: .couple, id: couple)
        let revision = Self.revision(access)
        let hasChanged = try state(.historyRefresh, owner, scope, in: ModelContext(container))?.lastTieID != revision
        do {
            try rememberRemovedPhotos(owner: owner, couple: couple, token: token)
        } catch where !hasChanged {
            // Nothing is emptied now. A full phone must not keep the keys shut, and the next launch tries again.
        }
        if hasChanged {
            try await rewind(owner: owner, couple: couple, scope: scope, access: access, token: token)
            // File writes are idempotent. A failure before this commit leaves the refresh retryable.
            try Task.checkCancellation()
            try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
                let context = ModelContext(container)
                if let memory = try state(.memories, owner, scope, in: context) {
                    memory.lastUpdatedAt = nil
                    memory.lastTieID = nil
                }
                try stamp(.historyRefresh, owner, scope, revision, in: context)
                try stamp(.approvedArchive, owner, scope, access.archive, in: context)
                try context.save()
            }
        }
        // An earlier build can have emptied the memories under these same keys. A full phone must not keep the
        // keys shut, and the next launch tries again.
        try? prepareWaitingMemories(owner: owner, couple: couple, token: token)
        // Before anything is read from the server again, so nothing the person deleted shows in between.
        try? resumeDeletions(owner: owner, token: token)
        return hasChanged
    }

    /// A key change can empty the memories, so what they know about removed photos goes into the writes first.
    private func rememberRemovedPhotos(owner: UUID, couple: UUID, token: LocalPrivacyWriteGuard.Token) throws {
        try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            try SwiftDataMemoryRecordRepository.rememberRemovedPhotos(owner: owner, couple: couple, in: context)
            guard context.hasChanges else { return }
            try context.save()
            PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: owner)
        }
    }

    private func resumeDeletions(owner: UUID, token: LocalPrivacyWriteGuard.Token) throws {
        try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            guard try SwiftDataPendingSyncOperationRepository.resumeDeletions(owner: owner, in: context) else { return }
            try context.save()
            PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: owner)
            LocalStoreChanges.post(.pendingOperations, ownerUserID: owner)
        }
    }

    private func prepareWaitingMemories(owner: UUID, couple: UUID, token: LocalPrivacyWriteGuard.Token) throws {
        let hasFilled = try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
            let context = ModelContext(container)
            context.autosaveEnabled = false
            let hasFilled = try SwiftDataMemoryRecordRepository.prepareWaiting(
                owner: owner, couple: couple, in: context
            )
            guard context.hasChanges else { return false }
            try context.save()
            // After the save, so a read that overlapped it can't put the old rows back.
            if hasFilled { MemoryRecordCache.shared.clear(ownerUserID: owner) }
            PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: owner)
            return hasFilled
        }
        if hasFilled { LocalStoreChanges.post(.memories, ownerUserID: owner) }
    }

    private func rewind(
        owner: UUID, couple: UUID, scope: SyncStreamScope, access: EncryptionAccessState.HistoryAccess,
        token: LocalPrivacyWriteGuard.Token
    ) async throws {
        let previous = try state(.approvedArchive, owner, scope, in: ModelContext(container))?.lastTieID
        let lost = access.losesAccess(to: previous)
        try await chats.rewindAfterHistoryChange(owner: owner, couple: couple, historyChanged: lost)
        try await stories.rewindAfterHistoryChange(owner: owner, couple: couple, historyChanged: lost)
        try await reactions.rewindAfterHistoryChange(owner: owner, couple: couple, historyChanged: lost)
        if lost {
            let lostArchive = access.lostPersonalKey(after: previous)
            try await reset(owner, couple, lostArchive)
            try redact(owner: owner, couple: couple, lostArchive: lostArchive, token: token)
        }
    }

    /// Clear and compact before writing the receipt. A disk error must retry the whole transition.
    private func redact(
        owner: UUID, couple: UUID, lostArchive: Bool, token: LocalPrivacyWriteGuard.Token
    ) throws {
        try Task.checkCancellation()
        try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
            let context = ModelContext(container)
            try SwiftDataMemoryRecordRepository.redactHistory(owner: owner, couple: couple, in: context)
            try ArchiveProjectionReset.redact(owner: owner, couple: couple, lostArchive: lostArchive, in: context)
            if context.hasChanges { try context.save() }
            // After the save, so a read that overlapped it can't put the old rows back.
            MemoryRecordCache.shared.clear(ownerUserID: owner)
            PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: owner)
        }
        try LocalStoreCompaction.compact(container)
        LocalStoreChanges.post(.memories, ownerUserID: owner)
        LocalStoreChanges.post(.ownLocation, ownerUserID: owner)
        LocalStoreChanges.post(.locationVisibility, ownerUserID: owner)
    }

    private func stamp(
        _ key: SyncStreamKey, _ owner: UUID, _ scope: SyncStreamScope, _ revision: UUID, in context: ModelContext
    ) throws {
        let receipt: LocalSyncState
        if let previous = try state(key, owner, scope, in: context) {
            receipt = previous
        } else {
            receipt = LocalSyncState(ownerUserID: owner, scopeKind: scope.kind, scopeID: scope.id, streamKey: key)
            context.insert(receipt)
        }
        receipt.markSucceeded(cursor: SyncCursor(tieID: revision))
    }

    private func state(
        _ key: SyncStreamKey, _ owner: UUID, _ scope: SyncStreamScope, in context: ModelContext
    ) throws -> LocalSyncState? {
        let id = LocalSyncState.makeKey(ownerUserID: owner, scopeKind: scope.kind, scopeID: scope.id, streamKey: key)
        var request = FetchDescriptor<LocalSyncState>(predicate: #Predicate { $0.key == id })
        request.fetchLimit = 1
        return try context.fetch(request).first
    }

    private static func revision(_ access: EncryptionAccessState.HistoryAccess) -> UUID {
        let stamp = [access.archive, access.revision].map(\.uuidString).joined(separator: ":")
        return SHA256.hash(data: Data(stamp.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
