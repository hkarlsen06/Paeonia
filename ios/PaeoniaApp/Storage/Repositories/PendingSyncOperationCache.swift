import Foundation
import SwiftData
import Synchronization

/// Process-wide cache of unfinished `PendingSyncOperationSnapshot` entries grouped by
/// operation kind and keyed by `ModelContainer` + `ownerUserID`.
///
/// Cold launch fans out ~15–25 `inFlightOperations(ownerUserID:kind:)` reads across feature
/// view models and Spotlight indexing when the outbox is usually empty. Caching one SQLite
/// scan per owner eliminates repeated 7-clause SwiftData `#Predicate` fetches while staying
/// write-through invalidated on every outbox mutation, redaction, or privacy purge.
nonisolated enum PendingSyncOperationCache {
    private final class ContainerBox: @unchecked Sendable {
        weak var container: ModelContainer?
        var byOwner: [UUID: [SyncPendingOperationKind: [PendingSyncOperationSnapshot]]] = [:]

        init(container: ModelContainer) {
            self.container = container
        }
    }

    private static let storage = Mutex<[ObjectIdentifier: ContainerBox]>([:])

    static func unfinished(
        for container: ModelContainer,
        ownerUserID: UUID,
        kind: SyncPendingOperationKind
    ) -> [PendingSyncOperationSnapshot]? {
        let key = ObjectIdentifier(container)
        return storage.withLock { map in
            guard let box = map[key], box.container === container,
                  let ownerKinds = box.byOwner[ownerUserID]
            else { return nil }
            return ownerKinds[kind] ?? []
        }
    }

    static func store(
        _ snapshots: [PendingSyncOperationSnapshot],
        for container: ModelContainer,
        ownerUserID: UUID
    ) {
        var grouped: [SyncPendingOperationKind: [PendingSyncOperationSnapshot]] = [:]
        for snapshot in snapshots {
            guard let kind = snapshot.operationKind else { continue }
            grouped[kind, default: []].append(snapshot)
        }
        let key = ObjectIdentifier(container)
        storage.withLock { map in
            if map.count > 4 {
                map = map.filter { $0.value.container != nil }
            }
            if let box = map[key], box.container === container {
                box.byOwner[ownerUserID] = grouped
            } else {
                let box = ContainerBox(container: container)
                box.byOwner[ownerUserID] = grouped
                map[key] = box
            }
        }
    }

    static func invalidate(container: ModelContainer, ownerUserID: UUID) {
        let key = ObjectIdentifier(container)
        storage.withLock { map in
            guard let box = map[key], box.container === container else { return }
            box.byOwner.removeValue(forKey: ownerUserID)
        }
    }

    static func invalidateContainer(_ container: ModelContainer) {
        let key = ObjectIdentifier(container)
        storage.withLock { map in
            guard let box = map[key], box.container === container else { return }
            box.byOwner.removeAll()
        }
    }
}
