import Foundation

/// The couple's stories and notes as the server last sent them, for one signed-in person, so
/// Home and the Stories archive show them offline and right after launch.
protocol StoriesCaching: Actor {
    func snapshot(ownerUserID: UUID) -> StoriesSnapshot
    /// The same, but throws when the phone can't read it now, such as while it is locked. For
    /// work that would post a deleted story, or delete a kept video, on an empty answer.
    func savedSnapshot(ownerUserID: UUID) throws -> StoriesSnapshot
    /// Replaces the whole snapshot. The live feed applies its pages through `update` instead.
    func save(_ snapshot: StoriesSnapshot, ownerUserID: UUID) async
    /// Counts the privacy purges. A change this phone started reads it first.
    var purgeGeneration: Int { get }
    /// A positive result permits removing the only other copy from the outbox.
    func keepUnconfirmedPost(
        _ post: PostStoryOperationPayload, ownerUserID: UUID, ifGeneration generation: Int
    ) -> Bool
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

extension StoriesCaching {
    func savedSnapshot(ownerUserID: UUID) throws -> StoriesSnapshot { snapshot(ownerUserID: ownerUserID) }

    func keepUnconfirmedPost(
        _: PostStoryOperationPayload, ownerUserID _: UUID, ifGeneration _: Int
    ) -> Bool { false }

    /// A refusal can race a withdrawal, another failed post or a privacy purge.
    /// Release the outbox copy only if this exact draft survived the write.
    func keepRefusedPost(
        _ post: PostStoryOperationPayload, ownerUserID owner: UUID, ifGeneration generation: Int
    ) async -> Bool {
        guard await update(ownerUserID: owner, ifGeneration: generation, {
            _ = $0.hold(post, owner: owner, unconfirmed: false)
        }) else { return false }
        let retained = snapshot(ownerUserID: owner)
        return generation == purgeGeneration && retained.refusedPost == post &&
            !retained.takenBackPostIDs.contains(post.storyID) && post.draft != nil
    }
}

extension StoriesSnapshot {
    nonisolated mutating func hold(
        _ post: PostStoryOperationPayload, owner: UUID, unconfirmed: Bool = true
    ) -> Bool {
        guard !takenBackPostIDs.contains(post.storyID),
              cursor == nil || cursor?.coupleID == post.upload.coupleID else { return false }
        if let delivered = stories.first(where: { $0.id == post.storyID }) {
            return delivered.authorUserID == owner && delivered.isSending != true &&
                delivered.mediaAssetID == post.upload.mediaAssetID && delivered.unreadable != true
        }
        guard post.draft != nil else { return false }
        if let refusedPost { return refusedPost == post }
        refusedPost = post
        unconfirmedPostID = unconfirmed ? post.storyID : nil
        return true
    }
}

actor FileStoriesCache: StoriesCaching {
    static let shared = FileStoriesCache()

    /// Bump when a stored type gains a required field. Preserve an unreadable
    /// or newer file because it can contain the only copy of a post.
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
        (try? loadSnapshot(ownerUserID: ownerUserID)) ?? StoriesSnapshot()
    }

    func savedSnapshot(ownerUserID: UUID) throws -> StoriesSnapshot {
        do {
            return try loadSnapshot(ownerUserID: ownerUserID) ?? StoriesSnapshot()
        } catch is DecodingError {
            // Damaged for good. Waiting on it would hold back every later story too.
            return StoriesSnapshot()
        } catch CocoaError.fileReadCorruptFile {
            return StoriesSnapshot()
        } catch {
            // The outbox waits for an unlocked phone on this error.
            throw ContentProtectionError.locked
        }
    }

    private func loadSnapshot(ownerUserID: UUID) throws -> StoriesSnapshot? {
        if let cached = cachedSnapshots[ownerUserID] {
            return cached
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL(for: ownerUserID))
        } catch CocoaError.fileReadNoSuchFile { return nil }
        let envelope = try decoder.decode(Envelope.self, from: data)
        guard envelope.ownerUserID == ownerUserID, envelope.schemaVersion <= Self.schemaVersion else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard envelope.schemaVersion == Self.schemaVersion else { return nil }
        cachedSnapshots[ownerUserID] = envelope.snapshot
        return envelope.snapshot
    }

    func save(_ snapshot: StoriesSnapshot, ownerUserID: UUID) async {
        let generation = purgeGeneration
        guard let current = try? loadSnapshot(ownerUserID: ownerUserID) ?? StoriesSnapshot() else { return }
        await evictPhotos(shownIn: current, notIn: snapshot)
        // A purge that ran during the eviction must not get the couple's stories back.
        guard generation == purgeGeneration, snapshot != current else { return }
        _ = write(snapshot, ownerUserID: ownerUserID)
    }

    private func write(_ snapshot: StoriesSnapshot, ownerUserID: UUID) -> Bool {
        do {
            try persist(snapshot, ownerUserID: ownerUserID)
        } catch {
            return false
        }
        cachedSnapshots[ownerUserID] = snapshot
        return true
    }

    func keepUnconfirmedPost(
        _ post: PostStoryOperationPayload, ownerUserID owner: UUID, ifGeneration generation: Int
    ) -> Bool {
        guard generation == purgeGeneration else { return false }
        do {
            var updated = try loadSnapshot(ownerUserID: owner) ?? StoriesSnapshot()
            guard updated.hold(post, owner: owner) else { return false }
            try persist(updated, ownerUserID: owner)
            cachedSnapshots[owner] = updated
            return true
        } catch {
            return false
        }
    }

    private func persist(_ snapshot: StoriesSnapshot, ownerUserID: UUID) throws {
        let envelope = Envelope(schemaVersion: Self.schemaVersion, ownerUserID: ownerUserID, snapshot: snapshot)
        try AppStoragePrivacy.write(encoder.encode(envelope), to: fileURL(for: ownerUserID), complete: true)
    }

    /// Refused posts and withdrawals belong to the outbox. Keep them even after key loss.
    func rewindAfterHistoryChange(owner: UUID, couple: UUID, historyChanged: Bool = false) throws {
        if historyChanged { purgeGeneration &+= 1 }
        guard var updated = try loadSnapshot(ownerUserID: owner),
              historyChanged || updated.cursor?.coupleID == couple else { return }
        if historyChanged {
            updated.stories = []
            updated.notes = []
        }
        updated.cursor = nil
        try persist(updated, ownerUserID: owner)
        cachedSnapshots[owner] = updated
    }

    func update(
        ownerUserID: UUID,
        ifGeneration generation: Int,
        _ change: @Sendable (inout StoriesSnapshot) -> Void
    ) async -> Bool {
        guard generation == purgeGeneration else { return false }
        guard let current = try? loadSnapshot(ownerUserID: ownerUserID) ?? StoriesSnapshot() else { return false }
        var preview = current
        change(&preview)
        await evictPhotos(shownIn: current, notIn: preview)
        // The eviction let other writes in, so read and apply the change again in one step.
        guard generation == purgeGeneration else { return false }
        guard preview != current else { return true }
        let latest = snapshot(ownerUserID: ownerUserID)
        var updated = latest
        change(&updated)
        guard updated != latest else { return true }
        return write(updated, ownerUserID: ownerUserID)
    }

    /// A failed verification leaves an asset ID on the placeholder. That ID must not
    /// keep a previous download alive, even if the same placeholder arrives again.
    /// Evict before writing so an interrupted deletion is retried on the next page.
    private func evictPhotos(shownIn previous: StoriesSnapshot, notIn current: StoriesSnapshot) async {
        guard let mediaCache else { return }
        var unshown = Set(current.stories.lazy.filter { $0.unreadable == true }.map(\.mediaAssetID))
        if previous.stories != current.stories {
            unshown.formUnion(previous.stories.lazy.map(\.mediaAssetID))
        }
        guard !unshown.isEmpty else { return }
        unshown.subtract(current.stories.lazy.filter { $0.unreadable != true }.map(\.mediaAssetID))
        if !unshown.isEmpty {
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
