import Foundation
import Synchronization

/// What the last successful look-back read returned, so Home can show the card on the first
/// frame of a cold launch instead of waiting for the network.
nonisolated struct LookBackCacheEntry: Codable, Equatable, Sendable {
    /// The couple the item belongs to. Nil when the app did not know the couple yet.
    var coupleID: UUID?
    /// Nil when the last read found nothing to show.
    var item: LookBackItem?
}

nonisolated protocol LookBackCaching: Sendable {
    /// The saved entry for the user, or nil when there is none, it is for another couple, or the
    /// file cannot be read. Never throws.
    func load(ownerUserID: UUID, coupleID: UUID?) -> LookBackCacheEntry?
    /// How many times the cache has been cleared. A read takes the count before it starts.
    func purgeCount() -> Int
    /// Saves unless the cache was cleared after `purgeCount` was read, so a read that was in flight
    /// during a privacy purge never writes private content back. Returns whether it saved.
    func save(_ entry: LookBackCacheEntry, ownerUserID: UUID, unlessPurgedSince purgeCount: Int) -> Bool
    /// Deletes everything. The privacy purge calls this when the user leaves or loses the relationship.
    func clearAll()
}

/// One JSON file per user under Application Support. A file from another schema version reads as a miss.
nonisolated final class FileLookBackCache: @unchecked Sendable, LookBackCaching {
    static let shared = FileLookBackCache()

    private static let schemaVersion = 1
    private static let mutationVersion = Mutex<UInt64>(0)
    private let directoryURL: URL
    private let lock = NSLock()
    private var purges = 0
    private var cachedEntries: [UUID: LookBackCacheEntry?] = [:]
    private var cacheVersion: UInt64 = FileLookBackCache.mutationVersion.withLock { $0 }

    nonisolated init(directoryURL: URL = FileLookBackCache.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    private nonisolated func syncCacheVersionLocked() {
        let current = Self.mutationVersion.withLock { $0 }
        if cacheVersion != current {
            cachedEntries.removeAll()
            cacheVersion = current
        }
    }

    private nonisolated func finishMutationLocked(keepOwnCache: () -> Void) {
        let expected = cacheVersion &+ 1
        let next = Self.mutationVersion.withLock { version -> UInt64 in
            version &+= 1
            return version
        }
        if next == expected {
            keepOwnCache()
        } else {
            cachedEntries.removeAll()
        }
        cacheVersion = next
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("LookBackCache", isDirectory: true)
    }

    nonisolated func load(ownerUserID: UUID, coupleID: UUID?) -> LookBackCacheEntry? {
        let entry: LookBackCacheEntry? = lock.withLock {
            syncCacheVersionLocked()
            if let existing = cachedEntries[ownerUserID] {
                return existing
            }
            guard let data = try? Data(contentsOf: fileURL(for: ownerUserID)),
                  let envelope = try? JSONDecoder().decode(Envelope.self, from: data),
                  envelope.schemaVersion == Self.schemaVersion,
                  envelope.ownerUserID == ownerUserID
            else {
                cachedEntries[ownerUserID] = .some(nil)
                return nil
            }
            cachedEntries[ownerUserID] = envelope.entry
            return envelope.entry
        }
        guard let entry else { return nil }
        if let coupleID, let cached = entry.coupleID, cached != coupleID { return nil }
        return entry
    }

    nonisolated func save(_ entry: LookBackCacheEntry, ownerUserID: UUID) {
        lock.withLock { write(entry, ownerUserID: ownerUserID) }
    }

    nonisolated func purgeCount() -> Int {
        lock.withLock { purges }
    }

    nonisolated func save(_ entry: LookBackCacheEntry, ownerUserID: UUID, unlessPurgedSince purgeCount: Int) -> Bool {
        lock.withLock {
            guard purges == purgeCount else { return false }
            write(entry, ownerUserID: ownerUserID)
            return true
        }
    }

    nonisolated func clearAll() {
        lock.withLock {
            syncCacheVersionLocked()
            purges += 1
            try? FileManager.default.removeItem(at: directoryURL)
            finishMutationLocked {
                cachedEntries.removeAll()
            }
        }
    }

    /// Call with the lock held.
    private nonisolated func write(_ entry: LookBackCacheEntry, ownerUserID: UUID) {
        syncCacheVersionLocked()
        let envelope = Envelope(schemaVersion: Self.schemaVersion, ownerUserID: ownerUserID, entry: entry)
        guard let data = try? JSONEncoder().encode(envelope) else { return }
        try? AppStoragePrivacy.write(data, to: fileURL(for: ownerUserID))
        finishMutationLocked {
            cachedEntries[ownerUserID] = entry
        }
    }

    private nonisolated func fileURL(for ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased() + ".json", isDirectory: false)
    }

    private nonisolated struct Envelope: Codable {
        let schemaVersion: Int
        let ownerUserID: UUID
        let entry: LookBackCacheEntry
    }
}
