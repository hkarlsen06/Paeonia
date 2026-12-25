import Foundation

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

nonisolated enum MemoryRecordCache {
    /// The decoded memories of each owner.
    static let shared = ContainerScopedCache<OwnerMemorySnapshot>()
}
