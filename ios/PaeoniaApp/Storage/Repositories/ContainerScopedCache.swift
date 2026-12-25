import Foundation
import SwiftData
import Synchronization

/// Process-wide cache of one value per owner in a `ModelContainer`, shared across the repositories on
/// that container. Every write, removal, redaction and privacy purge must invalidate it synchronously.
nonisolated final class ContainerScopedCache<Value: Sendable>: Sendable {
    private final class ContainerBox: @unchecked Sendable {
        weak var container: ModelContainer?
        var byOwner: [UUID: Value] = [:]

        init(container: ModelContainer) {
            self.container = container
        }
    }

    private struct Storage {
        var boxes: [ObjectIdentifier: ContainerBox] = [:]
        var writes: UInt64 = 0
    }

    private let storage = Mutex(Storage())

    /// Counts the writes. A reader takes it before it reads the store and passes it to `store`,
    /// so rows read before a write that has landed since are never kept.
    var writes: UInt64 { storage.withLock { $0.writes } }

    func value(for container: ModelContainer, ownerUserID: UUID) -> Value? {
        let key = ObjectIdentifier(container)
        return storage.withLock { state in
            guard let box = state.boxes[key], box.container === container else { return nil }
            return box.byOwner[ownerUserID]
        }
    }

    func store(_ value: Value, for container: ModelContainer, ownerUserID: UUID, readAt writes: UInt64) {
        let key = ObjectIdentifier(container)
        storage.withLock { state in
            guard state.writes == writes else { return }
            if state.boxes.count > 4 {
                state.boxes = state.boxes.filter { $0.value.container != nil }
            }
            if let box = state.boxes[key], box.container === container {
                box.byOwner[ownerUserID] = value
            } else {
                let box = ContainerBox(container: container)
                box.byOwner[ownerUserID] = value
                state.boxes[key] = box
            }
        }
    }

    func invalidate(container: ModelContainer, ownerUserID: UUID) {
        let key = ObjectIdentifier(container)
        storage.withLock { state in
            state.writes &+= 1
            guard let box = state.boxes[key], box.container === container else { return }
            box.byOwner.removeValue(forKey: ownerUserID)
        }
    }

    /// Forgets the owner's value in every container.
    func clear(ownerUserID: UUID) {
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
