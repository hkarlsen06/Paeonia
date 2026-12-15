import CryptoKit
import Foundation
import SwiftData

/// Importing a row, approving its keys or adding its signer doesn't change the row's date.
/// Stop live feeds first and replay incremental history once per verified change.
actor LegacyRefresh {
    private static let shared = LegacyRefresh(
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
        owner: UUID, couple: UUID?, ownRevision: UUID?, partnerRevision: UUID?,
        history: EncryptionAccessState.HistoryAccess?
    ) async throws -> Bool {
        try await shared.refresh(
            owner: owner, couple: couple, ownRevision: ownRevision, partnerRevision: partnerRevision, history: history
        )
    }

    func refresh(
        owner: UUID, couple: UUID?, ownRevision: UUID?, partnerRevision: UUID?,
        history: EncryptionAccessState.HistoryAccess? = nil
    ) async throws -> Bool {
        let partner = couple == nil ? nil : partnerRevision
        let access = couple == nil ? nil : history
        guard ownRevision != nil || partner != nil || access != nil else { return false }
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
        // An account observation and a partner completion can arrive during the same file write.
        if running { await withCheckedContinuation { waiting.append($0) } }
        running = true
        defer {
            if waiting.isEmpty { running = false } else { waiting.removeFirst().resume() }
        }
        try Task.checkCancellation()
        let scope = SyncStreamScope(kind: couple == nil ? .user : .couple, id: couple)
        let revision = Self.revision(ownRevision, partner, access)
        guard try state(.legacyImport, owner, scope, in: ModelContext(container))?.lastTieID != revision else {
            return false
        }
        if let couple {
            try await rewind(owner: owner, couple: couple, scope: scope, access: access, token: token)
        }
        // File writes are idempotent. A failure before this commit leaves the import retryable.
        try Task.checkCancellation()
        try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
            let context = ModelContext(container)
            if let memory = try state(.memories, owner, scope, in: context) {
                memory.lastUpdatedAt = nil
                memory.lastTieID = nil
            }
            try stamp(.legacyImport, owner, scope, revision, in: context)
            if let access {
                try stamp(.approvedArchive, owner, scope, access.archive, in: context)
            }
            try context.save()
        }
        return true
    }

    private func rewind(
        owner: UUID, couple: UUID, scope: SyncStreamScope, access: EncryptionAccessState.HistoryAccess?,
        token: LocalPrivacyWriteGuard.Token
    ) async throws {
        let previous = try state(.approvedArchive, owner, scope, in: ModelContext(container))?.lastTieID
        let lost = access?.losesAccess(to: previous) ?? false
        try await chats.rewindAfterImport(owner: owner, couple: couple, historyChanged: lost)
        try await stories.rewindAfterImport(owner: owner, couple: couple, historyChanged: lost)
        try await reactions.rewindAfterImport(owner: owner, couple: couple, historyChanged: lost)
        if lost {
            let lostArchive = access?.lostPersonalKey(after: previous) == true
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

    private static func revision(
        _ own: UUID?, _ partner: UUID?, _ access: EncryptionAccessState.HistoryAccess?
    ) -> UUID {
        let components = [own, partner, access?.archive, access?.revision]
        let stamp = components.map { $0?.uuidString ?? "-" }.joined(separator: ":")
        return SHA256.hash(data: Data(stamp.utf8)).withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }
}
