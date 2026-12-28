import Foundation
import SwiftData

protocol LocalPrivacyRecordPurging: Actor {
    func purgeDepartingUser(ownerUserID: UUID) async throws
    func hideRelationshipAccess(ownerUserID: UUID) async throws
    func purgeRelationshipContent(
        ownerUserID: UUID,
        clearAccessSnapshot: Bool
    ) async throws
}

actor SwiftDataLocalPrivacyRecordStore: LocalPrivacyRecordPurging {
    private let container: ModelContainer

    init(container: ModelContainer) {
        self.container = container
    }

    func purgeDepartingUser(ownerUserID: UUID) throws {
        let context = ModelContext(container)

        for value in try context.fetch(
            FetchDescriptor<LocalSyncState>(
                predicate: #Predicate { value in value.ownerUserID == ownerUserID }
            )
        ) {
            context.delete(value)
        }
        for value in try context.fetch(
            FetchDescriptor<LocalPendingSyncOperation>(
                predicate: #Predicate { value in value.ownerUserID == ownerUserID }
            )
        ) {
            context.delete(value)
        }
        for value in try context.fetch(
            FetchDescriptor<LocalAccessSyncSnapshot>(
                predicate: #Predicate { value in value.ownerUserID == ownerUserID }
            )
        ) {
            context.delete(value)
        }
        try deleteLocationRecords(ownerUserID: ownerUserID, in: context)
        PendingSharingChoiceLedger.shared.removeChoices(ownerUserID: ownerUserID)
        try deleteMemoryRecords(ownerUserID: ownerUserID, in: context)

        try context.save()
        clearCaches(ownerUserID: ownerUserID)
        try LocalStoreCompaction.compact(container)
        Self.postChanges(Self.purgedDomains, ownerUserID: ownerUserID)
    }

    /// Keeps the person's unconfirmed sharing choices. Their queued sharing
    /// change survives this scope, and without the choice a server value that
    /// has not seen it yet would show sharing as on again.
    ///
    /// Keeps the note of which keys opened here too. Without it, `HistoryRefresh` takes the same keys for
    /// new ones, and empties the memories, also the ones that wait to be sent.
    ///
    /// Every write that waits is marked, since the paywall holds it back from now on, also one that so far only
    /// lacked a connection.
    func hideRelationshipAccess(ownerUserID: UUID) throws {
        let context = ModelContext(container)
        for value in try context.fetch(
            FetchDescriptor<LocalPendingSyncOperation>(
                predicate: #Predicate { value in value.ownerUserID == ownerUserID && !value.waitedForSubscription }
            )
        ) where value.status.canStart || value.status == .sending {
            value.waitedForSubscription = true
        }
        try deleteRelationshipSyncState(ownerUserID: ownerUserID, except: .approvedArchive, in: context)
        try deleteLocationRecords(ownerUserID: ownerUserID, in: context)

        try context.save()
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: ownerUserID)
        try LocalStoreCompaction.compact(container)
        Self.postChanges([.locationVisibility, .ownLocation], ownerUserID: ownerUserID)
    }

    func purgeRelationshipContent(
        ownerUserID: UUID,
        clearAccessSnapshot: Bool
    ) throws {
        let context = ModelContext(container)
        try deleteRelationshipSyncState(ownerUserID: ownerUserID, in: context)
        for value in try context.fetch(
            FetchDescriptor<LocalPendingSyncOperation>(
                predicate: #Predicate { value in value.ownerUserID == ownerUserID }
            )
        ) {
            context.delete(value)
        }
        try deleteLocationRecords(ownerUserID: ownerUserID, in: context)
        PendingSharingChoiceLedger.shared.removeChoices(ownerUserID: ownerUserID)
        try deleteMemoryRecords(ownerUserID: ownerUserID, in: context)
        if clearAccessSnapshot {
            try deleteAccessSnapshot(ownerUserID: ownerUserID, in: context)
        }

        try context.save()
        clearCaches(ownerUserID: ownerUserID)
        try LocalStoreCompaction.compact(container)
        Self.postChanges(Self.purgedDomains, ownerUserID: ownerUserID)
    }

    /// Open screens re-read and drop what the purge removed. `.access` is left
    /// out on purpose. Root starts the purge from its access routing, so a post
    /// here would run that routing again.
    private static let purgedDomains: [LocalStoreDomain] = [
        .pendingOperations,
        .locationVisibility,
        .ownLocation,
        .memories,
    ]

    private static func postChanges(_ domains: [LocalStoreDomain], ownerUserID: UUID) {
        for domain in domains {
            LocalStoreChanges.post(domain, ownerUserID: ownerUserID)
        }
    }

    private func deleteRelationshipSyncState(
        ownerUserID: UUID,
        except kept: SyncStreamKey? = nil,
        in context: ModelContext
    ) throws {
        let userScope = SyncScopeKind.user.rawValue
        for value in try context.fetch(
            FetchDescriptor<LocalSyncState>(
                predicate: #Predicate { value in
                    value.ownerUserID == ownerUserID && value.scopeKindRawValue != userScope
                }
            )
        ) where kept == nil || value.streamKeyRawValue != kept?.rawValue {
            context.delete(value)
        }
    }

    private func deleteLocationRecords(
        ownerUserID: UUID,
        in context: ModelContext
    ) throws {
        for value in try context.fetch(
            FetchDescriptor<LocalLocationVisibilitySnapshot>(
                predicate: #Predicate { value in value.ownerUserID == ownerUserID }
            )
        ) {
            context.delete(value)
        }
        for value in try context.fetch(
            FetchDescriptor<LocalOwnLocationSnapshot>(
                predicate: #Predicate { value in value.ownerUserID == ownerUserID }
            )
        ) {
            context.delete(value)
        }
    }

    private func deleteMemoryRecords(
        ownerUserID: UUID,
        in context: ModelContext
    ) throws {
        for value in try context.fetch(
            FetchDescriptor<LocalMemoryRecord>(
                predicate: #Predicate { value in value.ownerUserID == ownerUserID }
            )
        ) {
            context.delete(value)
        }
    }

    /// After the save, so a read that overlapped it can't put the old rows back.
    private func clearCaches(ownerUserID: UUID) {
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: ownerUserID)
        MemoryRecordCache.shared.clear(ownerUserID: ownerUserID)
    }

    private func deleteAccessSnapshot(
        ownerUserID: UUID,
        in context: ModelContext
    ) throws {
        for value in try context.fetch(
            FetchDescriptor<LocalAccessSyncSnapshot>(
                predicate: #Predicate { value in value.ownerUserID == ownerUserID }
            )
        ) {
            context.delete(value)
        }
    }
}
