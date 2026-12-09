import Foundation

/// The couple's stories and notes as the server last sent them, for one signed-in person, so
/// Home and the Stories archive show them offline and right after launch.
protocol StoriesCaching: Actor {
    func snapshot(ownerUserID: UUID) -> StoriesSnapshot
    /// Replaces the whole snapshot. The live feed applies its pages through `update` instead.
    func save(_ snapshot: StoriesSnapshot, ownerUserID: UUID) async
    /// Counts the privacy purges. A change this phone started reads it first.
    var purgeGeneration: Int { get }
    /// Applies a change this phone made and the server accepted, in one step, so a live
    /// feed write can't land between the read and the write. Does nothing and returns
    /// false when a purge ran since `generation`, so an answer that arrives late never
    /// brings back content the purge removed.
    func update(
        ownerUserID: UUID,
        ifGeneration generation: Int,
        _ change: @Sendable (inout StoriesSnapshot) -> Void
    ) async -> Bool
    /// Called when the person leaves the paired state, so nothing stays on the phone.
    func clearAll()
}

actor FileStoriesCache: StoriesCaching {
    static let shared = FileStoriesCache()

    /// Bump when a stored type gains a required field. A file with another
    /// version reads as empty.
    private static let schemaVersion = 3

    private let directoryURL: URL
    private let mediaCache: (any MediaCacheEvicting)?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var cachedSnapshots: [UUID: StoriesSnapshot] = [:]
    private(set) var purgeGeneration = 0

    init(
        directoryURL: URL = FileStoriesCache.defaultDirectoryURL(),
        mediaCache: (any MediaCacheEvicting)? = MemoryMediaImageService.shared
    ) {
        self.directoryURL = directoryURL
        self.mediaCache = mediaCache
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("StoriesCache", isDirectory: true)
    }

    func snapshot(ownerUserID: UUID) -> StoriesSnapshot {
        if let cached = cachedSnapshots[ownerUserID] {
            return cached
        }
        guard let data = try? Data(contentsOf: fileURL(for: ownerUserID)),
              let envelope = try? decoder.decode(Envelope.self, from: data),
              envelope.schemaVersion == Self.schemaVersion,
              envelope.ownerUserID == ownerUserID
        else {
            return StoriesSnapshot()
        }
        cachedSnapshots[ownerUserID] = envelope.snapshot
        return envelope.snapshot
    }

    func save(_ snapshot: StoriesSnapshot, ownerUserID: UUID) async {
        let generation = purgeGeneration
        let current = self.snapshot(ownerUserID: ownerUserID)
        guard snapshot != current else { return }
        await evictPhotos(shownIn: current, notIn: snapshot)
        // A purge that ran during the eviction must not get the couple's stories back.
        guard generation == purgeGeneration else { return }
        write(snapshot, ownerUserID: ownerUserID)
    }

    private func write(_ snapshot: StoriesSnapshot, ownerUserID: UUID) {
        cachedSnapshots[ownerUserID] = snapshot
        let envelope = Envelope(schemaVersion: Self.schemaVersion, ownerUserID: ownerUserID, snapshot: snapshot)
        guard let data = try? encoder.encode(envelope) else { return }
        try? FileManager.default.createDirectory(at: directoryURL, withIntermediateDirectories: true)
        try? data.write(to: fileURL(for: ownerUserID), options: [.atomic])
    }

    func update(
        ownerUserID: UUID,
        ifGeneration generation: Int,
        _ change: @Sendable (inout StoriesSnapshot) -> Void
    ) async -> Bool {
        guard generation == purgeGeneration else { return false }
        let current = snapshot(ownerUserID: ownerUserID)
        var preview = current
        change(&preview)
        guard preview != current else { return true }
        await evictPhotos(shownIn: current, notIn: preview)
        // The eviction let other writes in, so read and apply the change again in one step.
        guard generation == purgeGeneration else { return false }
        let latest = snapshot(ownerUserID: ownerUserID)
        var updated = latest
        change(&updated)
        guard updated != latest else { return true }
        write(updated, ownerUserID: ownerUserID)
        return true
    }

    /// A story missing from the new snapshot was deleted by one of the partners. Its photo
    /// leaves the cache before the snapshot is written, so if the app ends in between, the
    /// next change sees it again.
    private func evictPhotos(shownIn previous: StoriesSnapshot, notIn current: StoriesSnapshot) async {
        let unshown = Set(previous.stories.map(\.mediaAssetID)).subtracting(current.stories.map(\.mediaAssetID))
        if let mediaCache, !unshown.isEmpty {
            await mediaCache.evict(mediaAssetIDs: Array(unshown))
        }
    }

    func clearAll() {
        purgeGeneration += 1
        cachedSnapshots.removeAll()
        guard FileManager.default.fileExists(atPath: directoryURL.path) else { return }
        try? FileManager.default.removeItem(at: directoryURL)
    }

    private func fileURL(for ownerUserID: UUID) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased() + ".json", isDirectory: false)
    }

    private struct Envelope: Codable {
        let schemaVersion: Int
        let ownerUserID: UUID
        let snapshot: StoriesSnapshot
    }
}
