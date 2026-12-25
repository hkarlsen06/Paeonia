import Foundation
import Synchronization

/// This person's Mail as the server last sent it, and the letter they are writing, for one
/// signed-in person. Only what `letters:get_letters` returned is stored, so a sealed letter,
/// or the note and photo of one not opened yet, never reach the partner's phone.
protocol MailCaching: Actor {
    /// Throws when the stored letters can't be read now, as while the phone is locked.
    func snapshot(ownerUserID: UUID) throws -> MailSnapshot
    /// The live feed's write.
    func save(_ snapshot: MailSnapshot, ownerUserID: UUID)
    /// Counts the purges of the stored letters. A change this phone started reads it first.
    var purgeGeneration: Int { get }
    /// Counts the purges of the letter being written. Kept apart, since a purge that only
    /// hides the relationship for a while removes the letters and keeps the draft.
    var draftGeneration: Int { get }
    /// Applies a change this phone made and the server accepted. Does nothing and returns
    /// false when a purge ran since `generation`, or when the stored letters can't be read.
    func update(
        ownerUserID: UUID, ifGeneration generation: Int, _ change: @Sendable (inout MailSnapshot) -> Void
    ) -> Bool
    /// The letter being written, its photo, and the draft generation they were read in. Throws
    /// when either can't be read now, as while the phone is locked. That is not "no draft", so
    /// nothing may be saved or removed on the strength of it.
    func storedDraft(ownerUserID: UUID) throws -> StoredLetterDraft
    /// Keeps the letter being written, or removes it with its photo when nil. Removes photo
    /// files the draft no longer names. Does nothing and returns false when drafts were purged since `generation`.
    func saveDraft(_ draft: LetterDraft?, ownerUserID: UUID, ifGeneration generation: Int) -> Bool
    /// Keeps the bytes of a picked photo, before the draft that names it. Returns false when it
    /// could not, or when drafts were purged since `generation`.
    func saveDraftPhoto(_ data: Data, id: UUID, ownerUserID: UUID, ifGeneration generation: Int) -> Bool
    /// Records `shown` as the letter photos this phone may hold, and returns the ones recorded
    /// before that are not in it. The record outlives the app, so a letter deleted while the
    /// app was closed still has its photo removed.
    func trackPhotos(_ shown: Set<UUID>, ownerUserID: UUID) -> Set<UUID>
    /// Removes every stored letter, when the person leaves the paired state.
    func clearAll()
    /// Removes every unsent letter, which only the author has seen.
    func clearDrafts()
}

actor FileMailCache: MailCaching {
    static let shared = FileMailCache()

    /// Bump when a stored type gains a required field. A file with another version reads as empty.
    private static let schemaVersion = 5
    private static let draftPhotoSuffix = ".draft-photo"
    private static let mutationVersion = Mutex<UInt64>(0)

    private let directoryURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    private var cachedSnapshots: [UUID: MailSnapshot] = [:]
    private var cachedTrackedPhotos: [UUID: Set<UUID>] = [:]
    /// Known `.draft-photo` filenames per user, loaded lazily so text-only draft saves
    /// skip `contentsOfDirectory` completely when no orphaned photo files exist.
    private var knownDraftPhotoFiles: [UUID: Set<String>] = [:]
    private var cacheVersion: UInt64 = FileMailCache.mutationVersion.withLock { $0 }
    private(set) var purgeGeneration = 0
    private(set) var draftGeneration = 0

    init(directoryURL: URL = FileMailCache.defaultDirectoryURL()) {
        self.directoryURL = directoryURL
    }

    private func syncCacheVersion() {
        let current = Self.mutationVersion.withLock { $0 }
        if cacheVersion != current {
            cachedSnapshots.removeAll()
            cachedTrackedPhotos.removeAll()
            knownDraftPhotoFiles.removeAll()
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
            cachedSnapshots.removeAll()
            cachedTrackedPhotos.removeAll()
            knownDraftPhotoFiles.removeAll()
        }
        cacheVersion = next
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MailCache", isDirectory: true)
    }

    func snapshot(ownerUserID: UUID) throws -> MailSnapshot {
        syncCacheVersion()
        if let cached = cachedSnapshots[ownerUserID] {
            return cached
        }
        let url = lettersURL(ownerUserID)
        let loaded = try stored(Envelope<MailSnapshot>.self, at: url, ownerUserID: ownerUserID) ?? MailSnapshot()
        cachedSnapshots[ownerUserID] = loaded
        return loaded
    }

    func save(_ snapshot: MailSnapshot, ownerUserID: UUID) {
        syncCacheVersion()
        write(snapshot, to: lettersURL(ownerUserID), ownerUserID: ownerUserID)
        finishMutation {
            cachedSnapshots[ownerUserID] = snapshot
        }
    }

    func update(
        ownerUserID: UUID,
        ifGeneration generation: Int,
        _ change: @Sendable (inout MailSnapshot) -> Void
    ) -> Bool {
        guard generation == purgeGeneration, var updated = try? snapshot(ownerUserID: ownerUserID) else {
            return false
        }
        change(&updated)
        save(updated, ownerUserID: ownerUserID)
        return true
    }

    func storedDraft(ownerUserID: UUID) throws -> StoredLetterDraft {
        let draft = try stored(Envelope<LetterDraft>.self, at: draftURL(ownerUserID), ownerUserID: ownerUserID)
        let photo = try draft?.content.photo.flatMap { try contents(of: draftPhotoURL(ownerUserID, $0.id)) }
        return StoredLetterDraft(draft: draft, photo: photo, generation: draftGeneration)
    }

    func saveDraft(_ draft: LetterDraft?, ownerUserID: UUID, ifGeneration generation: Int) -> Bool {
        guard generation == draftGeneration else { return false }
        syncCacheVersion()
        if let draft {
            // The file still holds the draft before this one, which may name another photo.
            guard write(draft, to: draftURL(ownerUserID), ownerUserID: ownerUserID) else { return false }
        } else {
            try? FileManager.default.removeItem(at: draftURL(ownerUserID))
        }
        let kept = draft?.content.photo.map { draftPhotoURL(ownerUserID, $0.id).lastPathComponent }
        let remaining = pruneDraftPhotos(for: ownerUserID, keeping: kept)
        finishMutation {
            knownDraftPhotoFiles[ownerUserID] = remaining
        }
        return true
    }

    func saveDraftPhoto(_ data: Data, id: UUID, ownerUserID: UUID, ifGeneration generation: Int) -> Bool {
        guard generation == draftGeneration else { return false }
        syncCacheVersion()
        let url = draftPhotoURL(ownerUserID, id)
        do {
            try AppStoragePrivacy.write(data, to: url, complete: true)
            finishMutation {
                knownDraftPhotoFiles[ownerUserID]?.insert(url.lastPathComponent)
            }
            return true
        } catch {
            return false
        }
    }

    func trackPhotos(_ shown: Set<UUID>, ownerUserID: UUID) -> Set<UUID> {
        syncCacheVersion()
        let url = photosURL(ownerUserID)
        let tracked: Set<UUID>
        if let cached = cachedTrackedPhotos[ownerUserID] {
            tracked = cached
        } else {
            // While the phone is locked, leave the saved photos for the next call to compare.
            guard let saved = try? stored(Envelope<Set<UUID>>.self, at: url, ownerUserID: ownerUserID) ?? [] else {
                return []
            }
            tracked = saved
            cachedTrackedPhotos[ownerUserID] = tracked
        }
        if tracked != shown {
            write(shown, to: url, ownerUserID: ownerUserID)
            finishMutation {
                cachedTrackedPhotos[ownerUserID] = shown
            }
        }
        return tracked.subtracting(shown)
    }

    /// The purge removes the photos too, so their record goes with the letters.
    func clearAll() {
        syncCacheVersion()
        purgeGeneration += 1
        remove { $0.hasSuffix(".letters.json") || $0.hasSuffix(".photos.json") }
        finishMutation {
            cachedSnapshots.removeAll()
            cachedTrackedPhotos.removeAll()
        }
        LocalStoreChanges.post(.mail, ownerUserID: nil)
    }

    /// Tells Mail, so a draft it read just before the purge leaves memory too.
    func clearDrafts() {
        syncCacheVersion()
        draftGeneration += 1
        remove { $0.hasSuffix(".draft.json") || $0.hasSuffix(Self.draftPhotoSuffix) }
        finishMutation {
            knownDraftPhotoFiles.removeAll()
        }
        LocalStoreChanges.post(.mail, ownerUserID: nil)
    }

    private func pruneDraftPhotos(for ownerUserID: UUID, keeping kept: String?) -> Set<String> {
        let prefix = ownerUserID.uuidString.lowercased() + "."
        let files: Set<String>
        if let known = knownDraftPhotoFiles[ownerUserID] {
            files = known
        } else {
            let entries = (try? FileManager.default.contentsOfDirectory(
                at: directoryURL, includingPropertiesForKeys: nil
            )) ?? []
            files = Set(entries.map(\.lastPathComponent).filter {
                $0.hasPrefix(prefix) && $0.hasSuffix(Self.draftPhotoSuffix)
            })
        }
        guard !files.isEmpty else {
            return []
        }
        var remaining = Set<String>()
        for name in files {
            if name == kept {
                remaining.insert(name)
            } else {
                try? FileManager.default.removeItem(at: directoryURL.appendingPathComponent(name, isDirectory: false))
            }
        }
        return remaining
    }

    private func remove(where matches: (String) -> Bool) {
        let files = (try? FileManager.default.contentsOfDirectory(at: directoryURL, includingPropertiesForKeys: nil))
            ?? []
        for file in files where matches(file.lastPathComponent) {
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Nil when there is no file, or one this version can't use. Throws when the file can't be
    /// read now, such as while the phone is locked.
    private func stored<Value: Decodable>(
        _ type: Envelope<Value>.Type, at url: URL, ownerUserID: UUID
    ) throws -> Value? {
        guard let data = try contents(of: url),
              let envelope = try? decoder.decode(type, from: data),
              envelope.schemaVersion == Self.schemaVersion,
              envelope.ownerUserID == ownerUserID
        else {
            return nil
        }
        return envelope.value
    }

    /// Nil when there is no file. Throws when there is one that can't be read now.
    private func contents(of url: URL) throws -> Data? {
        do { return try Data(contentsOf: url) } catch CocoaError.fileReadNoSuchFile { return nil }
    }

    /// False when the file is as it was, as on a full disk or a locked phone.
    @discardableResult
    private func write(_ value: some Codable, to url: URL, ownerUserID: UUID) -> Bool {
        let envelope = Envelope(schemaVersion: Self.schemaVersion, ownerUserID: ownerUserID, value: value)
        do {
            try AppStoragePrivacy.write(encoder.encode(envelope), to: url, complete: true)
            return true
        } catch {
            return false
        }
    }

    private func fileName(_ ownerUserID: UUID, _ suffix: String) -> URL {
        directoryURL.appendingPathComponent(ownerUserID.uuidString.lowercased() + suffix, isDirectory: false)
    }

    private func lettersURL(_ ownerUserID: UUID) -> URL { fileName(ownerUserID, ".letters.json") }
    private func draftURL(_ ownerUserID: UUID) -> URL { fileName(ownerUserID, ".draft.json") }
    private func photosURL(_ ownerUserID: UUID) -> URL { fileName(ownerUserID, ".photos.json") }
    private func draftPhotoURL(_ ownerUserID: UUID, _ photoID: UUID) -> URL {
        fileName(ownerUserID, "." + photoID.uuidString.lowercased() + Self.draftPhotoSuffix)
    }

    private struct Envelope<Value: Codable>: Codable {
        let schemaVersion: Int
        let ownerUserID: UUID
        let value: Value
    }
}
