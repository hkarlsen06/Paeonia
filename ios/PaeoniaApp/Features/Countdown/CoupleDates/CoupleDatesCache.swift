import Foundation
import Synchronization

/// The couple's countdowns and birthdays as the server last sent them, for one
/// signed-in person, so the timeline shows them offline and right after launch.
protocol CoupleDatesCaching: Actor {
    func dates(ownerUserID: UUID) -> CoupleDates
    /// The live feed's write.
    func save(_ dates: CoupleDates, ownerUserID: UUID)
    /// A write the server confirmed, applied before the live feed brings the same change.
    func apply(_ write: CoupleDatesWrite, ownerUserID: UUID)
    /// Called when the person leaves the paired state, so nothing stays on the phone.
    func clearAll()
}

actor FileCoupleDatesCache: CoupleDatesCaching {
    static let shared = FileCoupleDatesCache()

    /// Bump when a stored type gains a required field. A file with another
    /// version reads as empty.
    private static let schemaVersion = 2
    private static let mutationVersion = Mutex<UInt64>(0)

    private let directoryURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var cachedDates: [UUID: CoupleDates] = [:]
    private var cacheVersion: UInt64 = FileCoupleDatesCache.mutationVersion.withLock { $0 }

    init(directoryURL: URL = FileCoupleDatesCache.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    private func syncCacheVersion() {
        let current = Self.mutationVersion.withLock { $0 }
        if cacheVersion != current {
            cachedDates.removeAll()
            cacheVersion = current
        }
    }

    private func finishMutation(keepOwnCache: () -> Void) {
        let expected = cacheVersion &+ 1
        let next = Self.mutationVersion.withLock { version -> UInt64 in
            version &+= 1
            return version
        }
        if next == expected {
            keepOwnCache()
        } else {
            cachedDates.removeAll()
        }
        cacheVersion = next
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("CoupleDatesCache", isDirectory: true)
    }

    func dates(ownerUserID: UUID) -> CoupleDates {
        savedDates(ownerUserID: ownerUserID) ?? CoupleDates()
    }

    /// Nil when this phone has no list from the server or can't read it, so nobody takes that for an empty one.
    func savedDates(ownerUserID: UUID) -> CoupleDates? {
        syncCacheVersion()
        if let cached = cachedDates[ownerUserID] {
            return cached
        }
        guard let data = try? Data(contentsOf: fileURL(for: ownerUserID)),
              let envelope = try? decoder.decode(Envelope.self, from: data),
              envelope.schemaVersion == Self.schemaVersion,
              envelope.ownerUserID == ownerUserID
        else {
            return nil
        }
        cachedDates[ownerUserID] = envelope.dates
        return envelope.dates
    }

    func save(_ dates: CoupleDates, ownerUserID: UUID) {
        syncCacheVersion()
        let envelope = Envelope(schemaVersion: Self.schemaVersion, ownerUserID: ownerUserID, dates: dates)
        guard let data = try? encoder.encode(envelope) else { return }
        try? AppStoragePrivacy.write(data, to: fileURL(for: ownerUserID))
        finishMutation {
            cachedDates[ownerUserID] = dates
        }
    }

    func apply(_ write: CoupleDatesWrite, ownerUserID: UUID) {
        save(dates(ownerUserID: ownerUserID).applying([write]), ownerUserID: ownerUserID)
    }

    func clearAll() {
        syncCacheVersion()
        if FileManager.default.fileExists(atPath: directoryURL.path) {
            try? FileManager.default.removeItem(at: directoryURL)
        }
        finishMutation {
            cachedDates.removeAll()
        }
    }

    private func fileURL(for ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased() + ".json", isDirectory: false)
    }

    private struct Envelope: Codable {
        let schemaVersion: Int
        let ownerUserID: UUID
        let dates: CoupleDates
    }
}
