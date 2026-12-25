import Foundation

/// Only the app uses SwiftData. SwiftData's default store is in the primary App Group, where
/// Siri, WidgetKit and the notification extension also run, so a grouped store moves to the
/// app's own Application Support.
nonisolated struct LocalStoreFiles {
    static let directory = "PaeoniaStore"
    static let quarantine = ".unrecognized-store"
    let database: URL
    /// The store has its own private folder, which stays out of backups.
    private let hasPrivateFolder: Bool

    init(current: URL, group: URL?, support: URL) {
        if let group, Self.isGrouped(current, under: group) {
            hasPrivateFolder = true
            database = support.appending(path: Self.directory).appending(path: current.lastPathComponent)
        } else {
            hasPrivateFolder = false
            database = current
        }
    }

    /// On iOS resolving an existing group can yield /private/var while a
    /// missing database below it still starts with /var. Compare the known
    /// directory before resolving aliases so that a missing file does
    /// not change which store the next launch opens.
    private static func isGrouped(_ url: URL, under group: URL) -> Bool {
        let components = url.standardizedFileURL.pathComponents
        let root = group.standardizedFileURL.pathComponents
        if components.starts(with: root) { return true }
        let resolved = group.resolvingSymlinksInPath().pathComponents
        var parent = url.deletingLastPathComponent()
        while parent.pathComponents.count > 1 {
            if parent.resolvingSymlinksInPath().pathComponents == resolved { return true }
            parent.deleteLastPathComponent()
        }
        return false
    }

    init(database: URL) {
        self.database = database
        hasPrivateFolder = false
    }

    private var folder: URL { database.deletingLastPathComponent() }

    var isReadable: Bool {
        (try? Self.existing(at: database)) != nil
    }

    private static func files(at url: URL) -> [URL] {
        let support = ".\(url.deletingPathExtension().lastPathComponent)_SUPPORT"
        return [url] + ["-wal", "-shm", "-journal"].map { URL(fileURLWithPath: url.path + $0) }
            + [url.deletingLastPathComponent().appending(path: support)]
    }

    /// Missing is the only case that permits creating a file. An inaccessible
    /// sidecar can contain commits that have not reached the main database.
    static func existing(at url: URL) throws -> [URL] {
        try files(at: url).filter { file in
            let descriptor = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
            guard descriptor >= 0 else {
                if errno == ENOENT { return false }
                throw CocoaError(.fileReadNoPermission)
            }
            close(descriptor)
            return true
        }
    }

    func prepare() throws {
        let present = try Self.existing(at: database)
        guard present.isEmpty || present.first == database else { throw CocoaError(.fileReadCorruptFile) }
        if hasPrivateFolder {
            try AppStoragePrivacy.createDirectory(at: folder)
        } else {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        try excludeExistingFiles()
    }

    /// Called only after SwiftData opened the new database and ran any schema upgrade.
    func finish() throws {
        try excludeExistingFiles()
    }

    /// A schema migration, an unavailable key or a disk error never justifies
    /// starting over. Quarantine only a file that is demonstrably not SQLite.
    func quarantineUnrecognizedStore() throws -> Bool {
        let files = FileManager.default
        let existing = try Self.existing(at: database)
        guard existing.first == database, existing.count <= 2 else { return false }
        let signature = Data("SQLite format 3\0".utf8)
        let header = try Self.header(database)
        guard header.count == signature.count, header != signature else { return false }
        if existing.count == 2 {
            let sidecar = existing[1]
            guard sidecar.path == database.path + "-wal" else { return false }
            let magic = try Self.header(sidecar).prefix(4)
            guard magic != Data([0x37, 0x7f, 0x06, 0x82]), magic != Data([0x37, 0x7f, 0x06, 0x83]) else {
                return false
            }
        }
        let recovery = folder.appending(path: Self.quarantine)
        try AppStoragePrivacy.createDirectory(at: recovery)
        try Self.copyVerified(existing, into: recovery.appending(path: UUID().uuidString))
        for url in existing.reversed() { try files.removeItem(at: url) }
        return true
    }

    private static func header(_ url: URL) throws -> Data {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        return try handle.read(upToCount: 16) ?? Data()
    }

    private func excludeExistingFiles() throws {
        for url in try Self.existing(at: database) {
            try AppStoragePrivacy.excludeFromBackup(url)
        }
    }

    private static func copyVerified(_ originals: [URL], into folder: URL) throws {
        try AppStoragePrivacy.createDirectory(at: folder)
        for url in originals {
            try FileManager.default.copyItem(at: url, to: folder.appending(path: url.lastPathComponent))
        }
        try verify(originals, against: folder)
    }

    private static func verify(_ originals: [URL], against folder: URL) throws {
        for url in originals {
            let copy = folder.appending(path: url.lastPathComponent)
            guard FileManager.default.contentsEqual(atPath: url.path, andPath: copy.path) else {
                throw CocoaError(.fileReadCorruptFile)
            }
        }
    }
}
