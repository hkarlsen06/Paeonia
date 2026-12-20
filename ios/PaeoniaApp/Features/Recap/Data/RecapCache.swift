import Foundation
import Synchronization

nonisolated struct RecapCacheEntry: Codable, Equatable, Sendable {
    var coupleID: UUID?
    var recaps: [AnniversaryRecap]
}

nonisolated protocol RecapCaching: Sendable {
    func load(ownerUserID: UUID, coupleID: UUID?) -> RecapCacheEntry?
    func purgeCount() -> Int
    func save(_ entry: RecapCacheEntry, ownerUserID: UUID, unlessPurgedSince purgeCount: Int) -> Bool
    func clearAll()
}

nonisolated final class FileRecapCache: @unchecked Sendable, RecapCaching {
    static let shared = FileRecapCache()

    private static let schemaVersion = 1
    private static let mutationVersion = Mutex<UInt64>(0)
    private let directoryURL: URL
    private let lock = NSLock()
    private var purges = 0
    private var cachedEntries: [UUID: RecapCacheEntry?] = [:]
    private var cacheVersion: UInt64 = FileRecapCache.mutationVersion.withLock { $0 }

    init(directoryURL: URL = FileManager.default
        .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("RecapCache", isDirectory: true)) {
        self.directoryURL = directoryURL
    }

    private func syncCacheVersionLocked() {
        let current = Self.mutationVersion.withLock { $0 }
        if cacheVersion != current {
            cachedEntries.removeAll()
            cacheVersion = current
        }
    }

    private func finishMutationLocked(keepOwnCache: () -> Void) {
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

    func load(ownerUserID: UUID, coupleID: UUID?) -> RecapCacheEntry? {
        let entry: RecapCacheEntry? = lock.withLock {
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

    func purgeCount() -> Int {
        lock.withLock { purges }
    }

    func save(_ entry: RecapCacheEntry, ownerUserID: UUID, unlessPurgedSince purgeCount: Int) -> Bool {
        lock.withLock {
            guard purges == purgeCount else { return false }
            syncCacheVersionLocked()
            let envelope = Envelope(schemaVersion: Self.schemaVersion, ownerUserID: ownerUserID, entry: entry)
            guard let data = try? JSONEncoder().encode(envelope) else { return false }
            try? AppStoragePrivacy.write(data, to: fileURL(for: ownerUserID))
            finishMutationLocked {
                cachedEntries[ownerUserID] = entry
            }
            return true
        }
    }

    func clearAll() {
        lock.withLock {
            syncCacheVersionLocked()
            purges += 1
            try? FileManager.default.removeItem(at: directoryURL)
            finishMutationLocked {
                cachedEntries.removeAll()
            }
        }
    }

    private func fileURL(for ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased() + ".json", isDirectory: false)
    }

    private struct Envelope: Codable {
        let schemaVersion: Int
        let ownerUserID: UUID
        let entry: RecapCacheEntry
    }
}
