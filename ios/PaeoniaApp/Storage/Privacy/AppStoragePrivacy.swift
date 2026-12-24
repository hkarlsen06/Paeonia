import Foundation

/// App-owned files that are never a source of recovery on another device. Background
/// sync needs access after first unlock. Keep any stronger protection a writer chose.
nonisolated enum AppStoragePrivacy {
    static let completeAttributes: [FileAttributeKey: FileProtectionType] = [.protectionKey: .complete]
    static let completeWriteOptions: Data.WritingOptions = [.atomic, .completeFileProtection]

    private static let privateFolders = [
        "BoardGamesCache", "ChatAttachmentDrafts", "ChatVoiceDrafts", "ConsensioCache",
        "CoupleDatesCache", "DailyAnswerMediaDrafts", "DailyChallengeSnapshotCache",
        "ExquisiteCorpseCache", "FavoritesCache", "GameDrawings", "GamesCache", "GuessMySpotCache",
        "GuessMySpotPhotos", "HeartsCache", "LookBackCache", "MailCache", "MemoryDrafts",
        "MindMeldCache", "OutgoingMedia", "PiccanteCache", "ReactionsCache", "RecapCache",
        "StoriesCache", "StoryChainCache", "ThreadChatCache", "TopicsCache", "VisitsCache",
        WaitingLetterStore.folder, "WidgetDrawingDrafts",
    ]

    static func prepare() {
        try? AppPrivatePreferences.migrate(in: .standard)
        prepareBackgroundWork()
    }

    /// Filesystem sweeps safe to run off the main thread during launch so `PaeoniaApp.init`
    /// never blocks UIKit initialization with 28+ directory stats.
    static func prepareBackgroundWork() {
        try? PrivateMediaWorkspace.purge()
        prepareFiles(in: .applicationSupportDirectory)
    }

    static func prepareFiles(in support: URL) {
        let files = FileManager.default
        for name in privateFolders {
            let directory = support.appending(path: name)
            guard files.fileExists(atPath: directory.path) else { continue }
            if (try? directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup) != true {
                try? excludeFromBackup(directory)
            }
            if name == "StoriesCache" {
                // Existing story manifests predate complete protection. They may
                // contain captions and need the same guarantees as a fresh write.
                let entries = (try? files.contentsOfDirectory(
                    at: directory,
                    includingPropertiesForKeys: [
                        .isRegularFileKey, .isSymbolicLinkKey, .isExcludedFromBackupKey, .fileProtectionKey
                    ]
                )) ?? []
                for file in entries where file.pathExtension == "json" {
                    let flags = try? file.resourceValues(
                        forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .isExcludedFromBackupKey, .fileProtectionKey]
                    )
                    guard flags?.isRegularFile == true, flags?.isSymbolicLink == false else { continue }
                    if flags?.fileProtection != .complete {
                        try? files.setAttributes(completeAttributes, ofItemAtPath: file.path)
                    }
                    if flags?.isExcludedFromBackup != true {
                        try? excludeFromBackup(file)
                    }
                }
            }
        }
    }

    /// Every write recreates the protected parent if a previous purge removed it.
    static func write(_ data: Data, to url: URL, complete: Bool = false) throws {
        try createDirectory(at: url.deletingLastPathComponent())
        let options: Data.WritingOptions = complete
            ? completeWriteOptions : [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        try data.write(to: url, options: options)
        if complete { try excludeFromBackup(url) }
    }

    static func createDirectory(at directory: URL) throws {
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true,
            attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication]
        )
        try excludeFromBackup(directory)
    }

    static func excludeFromBackup(_ url: URL) throws {
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try url.setResourceValues(values)
    }

    static func purgeRecoveryFiles() throws {
        try PrivateMediaWorkspace.purge()
        guard let store = PaeoniaLocalStore.sharedIfAvailable else { throw ContentProtectionError.locked }
        try store.retrySecondaryRecoveryBeforePurge()
        try purgeStoreRecovery(in: .applicationSupportDirectory)
    }

    static func purgeStoreRecovery(in support: URL) throws {
        for folder in [support, support.appending(path: LocalStoreFiles.directory)] {
            let url = folder.appending(path: LocalStoreFiles.quarantine)
            if FileManager.default.fileExists(atPath: url.path) { try FileManager.default.removeItem(at: url) }
        }
    }
}
