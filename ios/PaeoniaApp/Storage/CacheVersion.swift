import Foundation
import Synchronization

/// Counts the writes and purges of one kind of file cache. Every instance of that cache shares it.
nonisolated final class CacheWrites: Sendable {
    private let count = Mutex<UInt64>(0)

    fileprivate var current: UInt64 { count.withLock { $0 } }

    fileprivate func add() -> UInt64 {
        count.withLock {
            $0 &+= 1
            return $0
        }
    }
}

/// What one cache instance has seen of the shared count. When another instance wrote or purged, the
/// owner drops what it holds in memory, so purged private content never comes back from an old copy.
nonisolated struct CacheVersion {
    private let writes: CacheWrites
    private var seen: UInt64

    init(_ writes: CacheWrites) {
        self.writes = writes
        seen = writes.current
    }

    /// Catches up before a read or a write. Returns whether another instance wrote since the last call.
    mutating func missedWrites() -> Bool {
        let current = writes.current
        defer { seen = current }
        return seen != current
    }

    /// Counts this instance's own write. Returns whether another instance wrote meanwhile.
    mutating func addWrite() -> Bool {
        let expected = seen &+ 1
        seen = writes.add()
        return seen != expected
    }
}
