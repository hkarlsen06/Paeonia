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

    private let defaults: UserDefaults
    private let directoryURL: URL
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()
    /// The media last written per user, so typing in the title or note doesn't
    /// rewrite every photo file on each keystroke.
    private var writtenMedia: [UUID: [UUID]] = [:]

    init(
        defaults: UserDefaults = .standard,
        directoryURL: URL = LocalMemoryDraftStore.defaultDirectoryURL()
    ) {
        self.defaults = defaults
        self.directoryURL = directoryURL
    }

    nonisolated static func defaultDirectoryURL() -> URL {
        FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("MemoryDrafts", isDirectory: true)
    }

    func draft(for userID: UUID) throws -> MemoryDraft? {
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
            try writePhotos(draft.media, userID: userID)
            writtenMedia[userID] = mediaIDs
        }
        defaults.set(data, forKey: key(for: userID))
    }

    func clearDraft(for userID: UUID) {
        defaults.removeObject(forKey: key(for: userID))
        try? FileManager.default.removeItem(at: userDirectory(for: userID))
        try? FileManager.default.removeItem(at: stagingDirectory(for: userID))
        writtenMedia[userID] = nil
    }

    /// Writes the photos to a staging directory and swaps it in only when every file
    /// was written, so a failed write leaves the previously saved photos in place. Each
    /// photo's file is named by its place in `media`.
    private func writePhotos(_ media: [MemoryDraftMedia], userID: UUID) throws {
        let fileManager = FileManager.default
        let directory = userDirectory(for: userID)
        let photos = media.enumerated().compactMap { index, item in item.photoData.map { (index, $0) } }
        guard !photos.isEmpty else {
            try? fileManager.removeItem(at: directory)
            return
        }

        let staging = stagingDirectory(for: userID)
        do {
            try? fileManager.removeItem(at: staging)
            try AppStoragePrivacy.createDirectory(at: directoryURL)
            try AppStoragePrivacy.createDirectory(at: staging)
            for (index, data) in photos {
                try data.write(
                    to: staging.appendingPathComponent("\(index)"), options: [.atomic, .completeFileProtection]
                )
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
        let prefix = key(forUserIDString: "")
        var names = Set<String>()
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(prefix) {
            guard let data = try? defaults.privateData(forKey: key),
                  let stored = try? decoder.decode(StoredDraft.self, from: data)
            else { continue }
            names.formUnion(stored.media.compactMap { ($0.video ?? $0.motion)?.fileName })
        }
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
