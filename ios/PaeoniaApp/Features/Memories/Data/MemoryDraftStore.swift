import Foundation

/// Local persistence for a half-written new memory, so it survives the Memories tab
/// being torn down (for example when the app switches to the paywall or an account
/// notice) and an app relaunch. One draft per user, so one person's unsaved memory
/// never shows up in another person's session on a shared device.
protocol MemoryDraftStoring: AnyObject {
    func draft(for userID: UUID) throws -> MemoryDraft?
    /// Saves the draft, or removes the stored one when the draft has no content.
    func setDraft(_ draft: MemoryDraft, for userID: UUID) throws
    func clearDraft(for userID: UUID)
}

/// Preserve the original until the person explicitly accepts a partial restore.
struct IncompleteMemoryDraft: Error {
    let readable: MemoryDraft
}

/// Text fields go to `UserDefaults` as one JSON blob per user, like the daily answer
/// drafts. Picked photos are written as files in a private directory, like the staged
/// daily answer media, so large images stay out of `UserDefaults`. A picked video is
/// already a file, so the blob keeps only its name. Reads and writes fail as a whole,
/// so a restored draft never silently omits an attachment.
final class LocalMemoryDraftStore: MemoryDraftStoring {
    static let shared = LocalMemoryDraftStore()

    /// Shipped drafts keep this key. New optional fields decode as nil for older drafts.
    private static let schemaVersion = 2
    private static var mutationVersion: UInt64 = 0

    private let defaults: UserDefaults
    private let directoryURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// The media last written per user, so typing in the title or note doesn't
    /// rewrite every photo file on each keystroke, and adding/removing one photo
    /// hard-links unchanged photos instead of rewriting megabytes to flash.
    private var writtenMedia: [UUID: [UUID]] = [:]
    private var cachedVideoFileNames: Set<String>?
    private var cacheVersion: UInt64 = LocalMemoryDraftStore.mutationVersion

    init(
        defaults: UserDefaults = .standard,
        directoryURL: URL = LocalMemoryDraftStore.defaultDirectoryURL()
    ) {
        self.defaults = defaults
        self.directoryURL = directoryURL
    }

    private func syncCacheVersion() {
        if cacheVersion != Self.mutationVersion {
            writtenMedia.removeAll()
            cachedVideoFileNames = nil
            cacheVersion = Self.mutationVersion
        }
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MemoryDrafts", isDirectory: true)
    }

    func draft(for userID: UUID) throws -> MemoryDraft? {
        syncCacheVersion()
        guard let data = try defaults.privateData(forKey: key(for: userID)) else { return nil }
        let stored = try decoder.decode(StoredDraft.self, from: data)
        var incomplete = false
        let media = stored.media.enumerated().compactMap { index, item -> MemoryDraftMedia? in
            let content: MemoryDraftMedia.Content
            do {
                if let video = item.video {
                    content = .video(try video.prepared())
                } else {
                    let photo = try Data(contentsOf: photoURL(userID: userID, index: index))
                    if let motion = item.motion, let clip = try? motion.prepared() {
                        content = .livePhoto(photo, motion: clip)
                    } else {
                        if item.motion != nil { incomplete = true }
                        content = .photo(photo)
                    }
                }
            } catch {
                incomplete = true
                return nil
            }
            return MemoryDraftMedia(content: content, accessibilityText: item.accessibilityText)
        }
        let draft = MemoryDraft(
            title: stored.title,
            date: stored.date,
            note: stored.note,
            media: media,
            place: stored.place,
            visitID: stored.visitID
        )
        guard !incomplete else { throw IncompleteMemoryDraft(readable: draft) }
        writtenMedia[userID] = media.map(\.id)
        return draft.isEmpty ? nil : draft
    }

    func setDraft(_ draft: MemoryDraft, for userID: UUID) throws {
        syncCacheVersion()
        guard !draft.isEmpty else {
            clearDraft(for: userID)
            return
        }

        let mediaIDs = draft.media.map(\.id)
        let stored = StoredDraft(
            schemaVersion: Self.schemaVersion,
            title: draft.title,
            date: draft.date,
            note: draft.note,
            media: draft.media.map { item in
                StoredMedia(
                    accessibilityText: item.accessibilityText,
                    video: item.video.map(StoredVideo.init),
                    motion: item.motion.map(StoredVideo.init)
                )
            },
            place: draft.place,
            visitID: draft.visitID
        )
        let data = try AppPrivatePreferences.seal(encoder.encode(stored), key: key(for: userID))
        if writtenMedia[userID] != mediaIDs {
            let previousIndexByID = Dictionary(
                (writtenMedia[userID] ?? []).enumerated().map { ($1, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            try writePhotos(draft.media, userID: userID, previousIndexByID: previousIndexByID)
            writtenMedia[userID] = mediaIDs
        }
        defaults.set(data, forKey: key(for: userID))
        Self.mutationVersion &+= 1
        cacheVersion = Self.mutationVersion
        cachedVideoFileNames = nil
    }

    func clearDraft(for userID: UUID) {
        syncCacheVersion()
        defaults.removeObject(forKey: key(for: userID))
        try? FileManager.default.removeItem(at: userDirectory(for: userID))
        try? FileManager.default.removeItem(at: stagingDirectory(for: userID))
        writtenMedia[userID] = nil
        Self.mutationVersion &+= 1
        cacheVersion = Self.mutationVersion
        cachedVideoFileNames = nil
    }

    /// Writes the photos to a staging directory and swaps it in only when every file
    /// was written, so a failed write leaves the previously saved photos in place. Each
    /// photo's file is named by its place in `media`. Unchanged photos already on disk are
    /// hard-linked into staging in O(1) instead of rewriting megabytes on every add/remove.
    private func writePhotos(
        _ media: [MemoryDraftMedia],
        userID: UUID,
        previousIndexByID: [UUID: Int]
    ) throws {
        let fileManager = FileManager.default
        let directory = userDirectory(for: userID)
        let photos = media.enumerated().compactMap { index, item in
            item.photoData.map { (index: index, id: item.id, data: $0) }
        }
        guard !photos.isEmpty else {
            try? fileManager.removeItem(at: directory)
            return
        }

        let staging = stagingDirectory(for: userID)
        do {
            try? fileManager.removeItem(at: staging)
            try AppStoragePrivacy.createDirectory(at: directoryURL)
            try AppStoragePrivacy.createDirectory(at: staging)
            for photo in photos {
                let targetURL = staging.appendingPathComponent("\(photo.index)")
                if let previousIndex = previousIndexByID[photo.id] {
                    let existingURL = directory.appendingPathComponent("\(previousIndex)")
                    if (try? fileManager.linkItem(at: existingURL, to: targetURL)) != nil {
                        continue
                    }
                }
                // `staging` is swapped atomically into `directory` below, so per-file writes
                // don't need an extra temp file rename.
                try photo.data.write(to: targetURL, options: [.completeFileProtection])
            }
            if fileManager.fileExists(atPath: directory.path) {
                _ = try fileManager.replaceItemAt(directory, withItemAt: staging)
            } else {
                try fileManager.moveItem(at: staging, to: directory)
            }
            return
        } catch {
            try? fileManager.removeItem(at: staging)
            throw error
        }
    }

    /// The video files that any saved draft names, of every account on this phone.
    func videoFileNamesInAllDrafts() -> Set<String> {
        syncCacheVersion()
        if let cachedVideoFileNames {
            return cachedVideoFileNames
        }
        let prefix = key(forUserIDString: "")
        var names = Set<String>()
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            guard let data = try? defaults.privateData(forKey: key),
                  let stored = try? decoder.decode(StoredDraft.self, from: data)
            else { continue }
            names.formUnion(stored.media.compactMap { ($0.video ?? $0.motion)?.fileName })
        }
        cachedVideoFileNames = names
        return names
    }

    private func key(for userID: UUID) -> String {
        key(forUserIDString: userID.uuidString)
    }

    private func key(forUserIDString userID: String) -> String {
        "paeonia.memories.draft.v\(Self.schemaVersion).\(userID)"
    }

    private func stagingDirectory(for userID: UUID) -> URL {
        directoryURL.appending(path: "\(userID.uuidString.lowercased()).staging", directoryHint: .isDirectory)
    }

    private func userDirectory(for userID: UUID) -> URL {
        directoryURL.appendingPathComponent(userID.uuidString.lowercased(), isDirectory: true)
    }

    private func photoURL(userID: UUID, index: Int) -> URL {
        userDirectory(for: userID).appendingPathComponent("\(index)", isDirectory: false)
    }
}

private struct StoredDraft: Codable {
    var schemaVersion: Int
    var title: String
    var date: Date
    var note: String
    var media: [StoredMedia]
    var place: MemoryPlace?
    var visitID: UUID?
}

private struct StoredMedia: Codable {
    var accessibilityText: String
    /// Nil for a photo, whose bytes are a file in the user's draft directory.
    var video: StoredVideo?
    var motion: StoredVideo?
}

/// A prepared video by file name, since the app's container path can change between launches.
private struct StoredVideo: Codable {
    var fileName: String
    var width: Int
    var height: Int
    var durationMs: Int
    var byteSize: Int64

    init(_ video: PreparedVideo) {
        fileName = video.fileURL.lastPathComponent
        width = video.width
        height = video.height
        durationMs = video.durationMs
        byteSize = video.byteSize
    }

    /// Throws when the file is gone, so the draft fails as a whole instead of losing the video.
    func prepared() throws -> PreparedVideo {
        guard !fileName.isEmpty, fileName != ".", fileName != "..", !fileName.contains("/") else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let fileURL = MemoryDraftMedia.videoDirectoryURL().appendingPathComponent(fileName, isDirectory: false)
        guard FileManager.default.fileExists(atPath: fileURL.path) else { throw CocoaError(.fileReadNoSuchFile) }
        return PreparedVideo(fileURL: fileURL, width: width, height: height, durationMs: durationMs, byteSize: byteSize)
    }
}
