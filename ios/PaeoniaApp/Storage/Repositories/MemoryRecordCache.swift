import Foundation
import SwiftData
import Synchronization

nonisolated struct OwnerMemorySnapshot: Sendable {
    let all: [MemoryRecord]
    let visible: [MemoryRecord]
    let byID: [UUID: MemoryRecord]

    init(all: [MemoryRecord]) {
        self.all = all
        self.visible = all.filter(\.snapshot.isVisible)
        var indexed: [UUID: MemoryRecord] = [:]
        indexed.reserveCapacity(all.count)
        for record in all {
            indexed[record.snapshot.memoryID] = record
        }
        self.byID = indexed
    }
}

/// Process-wide cache of decoded `MemoryRecord` snapshots keyed by `ModelContainer` identity.
/// Shared across repository instances on the same container and cleared synchronously on any
/// write, removal, key-revocation redaction, or privacy purge.
nonisolated enum MemoryRecordCache {
    private final class ContainerBox: @unchecked Sendable {
        weak var container: ModelContainer?
        var byOwner: [UUID: OwnerMemorySnapshot] = [:]

        init(container: ModelContainer) {
            self.container = container
        }
    }

    private static let storage = Mutex<[ObjectIdentifier: ContainerBox]>([:])

    static func snapshot(for container: ModelContainer, ownerUserID: UUID) -> OwnerMemorySnapshot? {
        let key = ObjectIdentifier(container)
        return storage.withLock { map in
            guard let box = map[key], box.container === container else { return nil }
            return box.byOwner[ownerUserID]
        }
    }

    static func store(_ snapshot: OwnerMemorySnapshot, for container: ModelContainer, ownerUserID: UUID) {
        let key = ObjectIdentifier(container)
        storage.withLock { map in
            if map.count > 4 {
                map = map.filter { $0.value.container != nil }
            }
            if let box = map[key], box.container === container {
                box.byOwner[ownerUserID] = snapshot
            } else {
                let box = ContainerBox(container: container)
                box.byOwner[ownerUserID] = snapshot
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

    static func clear(ownerUserID: UUID) {
        storage.withLock { map in
            for (key, box) in map {
                guard box.container != nil else {
                    map.removeValue(forKey: key)
                    continue
                }
                box.byOwner.removeValue(forKey: ownerUserID)
            }
        }
    }
}
