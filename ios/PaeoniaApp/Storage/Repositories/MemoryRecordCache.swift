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

    private struct Storage {
        var boxes: [ObjectIdentifier: ContainerBox] = [:]
        var writes: UInt64 = 0
    }

    private static let storage = Mutex(Storage())

    /// Counts the writes. A reader takes it before it reads the store and passes it to `store`,
    /// so rows read before a write that has landed since are never kept.
    static var writes: UInt64 { storage.withLock { $0.writes } }

    static func snapshot(for container: ModelContainer, ownerUserID: UUID) -> OwnerMemorySnapshot? {
        let key = ObjectIdentifier(container)
        return storage.withLock { state in
            guard let box = state.boxes[key], box.container === container else { return nil }
            return box.byOwner[ownerUserID]
        }
    }

    static func store(
        _ snapshot: OwnerMemorySnapshot, for container: ModelContainer, ownerUserID: UUID, readAt writes: UInt64
    ) {
        let key = ObjectIdentifier(container)
        storage.withLock { state in
            guard state.writes == writes else { return }
            if state.boxes.count > 4 {
                state.boxes = state.boxes.filter { $0.value.container != nil }
            }
            if let box = state.boxes[key], box.container === container {
                box.byOwner[ownerUserID] = snapshot
            } else {
                let box = ContainerBox(container: container)
                box.byOwner[ownerUserID] = snapshot
                state.boxes[key] = box
            }
        }
    }

    static func invalidate(container: ModelContainer, ownerUserID: UUID) {
        let key = ObjectIdentifier(container)
        storage.withLock { state in
            state.writes &+= 1
            guard let box = state.boxes[key], box.container === container else { return }
            box.byOwner.removeValue(forKey: ownerUserID)
        }
    }

    static func clear(ownerUserID: UUID) {
        storage.withLock { state in
            state.writes &+= 1
            for (key, box) in state.boxes {
                guard box.container != nil else {
                    state.boxes.removeValue(forKey: key)
                    continue
                }
                box.byOwner.removeValue(forKey: ownerUserID)
            }
        }
    }
}
