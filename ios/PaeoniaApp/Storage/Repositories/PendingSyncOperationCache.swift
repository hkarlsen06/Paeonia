import Foundation
import SwiftData

/// Process-wide cache of unfinished `PendingSyncOperationSnapshot` entries grouped by
/// operation kind and keyed by `ModelContainer` + `ownerUserID`.
///
/// Cold launch fans out ~15–25 `inFlightOperations(ownerUserID:kind:)` reads across feature
/// view models and Spotlight indexing when the outbox is usually empty. Caching one SQLite
/// scan per owner eliminates repeated 7-clause SwiftData `#Predicate` fetches while staying
/// write-through invalidated on every outbox mutation, redaction, or privacy purge.
nonisolated enum PendingSyncOperationCache {
    static let shared = ContainerScopedCache<[SyncPendingOperationKind: [PendingSyncOperationSnapshot]]>()

    /// Nil when the owner's operations are not cached, and empty when none of this kind is unfinished.
    static func unfinished(
        for container: ModelContainer,
        ownerUserID: UUID,
        kind: SyncPendingOperationKind
    ) -> [PendingSyncOperationSnapshot]? {
        shared.value(for: container, ownerUserID: ownerUserID).map { $0[kind] ?? [] }
    }

    static func store(
        _ snapshots: [PendingSyncOperationSnapshot],
        for container: ModelContainer,
        ownerUserID: UUID,
        readAt writes: UInt64
    ) {
        var grouped: [SyncPendingOperationKind: [PendingSyncOperationSnapshot]] = [:]
        for snapshot in snapshots {
            guard let kind = snapshot.operationKind else { continue }
            grouped[kind, default: []].append(snapshot)
        }
        shared.store(grouped, for: container, ownerUserID: ownerUserID, readAt: writes)
    }
}
