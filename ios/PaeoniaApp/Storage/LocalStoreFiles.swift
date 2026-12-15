import Foundation

/// Only the app uses SwiftData. Older builds let SwiftData choose the primary
/// App Group, where Siri, WidgetKit and the notification extension also run.
nonisolated struct LocalStoreFiles {
    static let directory = "PaeoniaStore"
    static let quarantine = ".unrecognized-store"
    private static let original = ".previous-store"
    let database: URL
    let legacy: URL?

    init(current: URL, group: URL?, support: URL) {
        if let group, Self.isGrouped(current, under: group) {
            legacy = current
            database = support.appending(path: Self.directory).appending(path: current.lastPathComponent)
        } else {
            legacy = nil
            database = current
        }
    }

    /// On iOS resolving an existing group can yield /private/var while a
    /// missing database below it still starts with /var. Compare the known
    /// directory before resolving aliases so moving the original does not
    /// change which store the next launch opens.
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
        legacy = nil
    }

    private var folder: URL { database.deletingLastPathComponent() }
    private var backup: URL { folder.appending(path: Self.original) }

    var isReadable: Bool {
        do {
            let current = try Self.existing(at: database)
            if let legacy, current.isEmpty || FileManager.default.fileExists(atPath: backup.path) {
                _ = try Self.existing(at: legacy)
            }
            return true
        } catch { return false }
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
        // A pre-existing private store is authoritative. Handle a second store
        // only after SwiftData has confirmed that the private one opens.
        if let legacy, present.isEmpty { try migrate(from: legacy) }
        if legacy == nil {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } else {
            try AppStoragePrivacy.createDirectory(at: folder)
        }
        try excludeExistingFiles()
    }

    private func migrate(from legacy: URL) throws {
        let files = FileManager.default
        let source = try Self.existing(at: legacy)
        guard !files.fileExists(atPath: backup.path) else { throw CocoaError(.fileReadCorruptFile) }
        guard !source.isEmpty else { return }
        guard source.first == legacy else { throw CocoaError(.fileReadCorruptFile) }

        // Source, staging and destination are never opened concurrently. A crash
        // before the final rename leaves the original untouched and authoritative.
        let staging = folder.deletingLastPathComponent().appending(path: ".PaeoniaStore-migration")
        if files.fileExists(atPath: staging.path) { try files.removeItem(at: staging) }
        try AppStoragePrivacy.createDirectory(at: staging)
        defer { try? files.removeItem(at: staging) }
        let original = staging.appending(path: Self.original)
        try Self.copyVerified(source, into: original)
        try Self.copyVerified(source, into: staging)
        if files.fileExists(atPath: folder.path), try files.contentsOfDirectory(atPath: folder.path).isEmpty {
            try files.removeItem(at: folder)
        }
        try files.moveItem(at: staging, to: folder)
    }

    /// Called only after SwiftData opened the new database and ran any schema upgrade.
    func finish() throws {
        try excludeExistingFiles()
        let files = FileManager.default
        guard let legacy, files.fileExists(atPath: backup.path) else { return }
        let source = try Self.existing(at: legacy)
        try Self.verify(source, against: backup)
        // Remove the primary file last so a restart can finish a partial cleanup.
        for item in source.reversed() { try files.removeItem(at: item) }
        try files.removeItem(at: backup)
    }

    /// A schema migration, an unavailable key or a disk error never justifies
    /// starting over. Quarantine only a file that is demonstrably not SQLite.
    func quarantineUnrecognizedStore() throws -> Bool {
        let files = FileManager.default
        guard !files.fileExists(atPath: backup.path) else { return false }
        // Replacing the private file here would promote potentially stale
        // shared data, including writes for an account that has signed out.
        if let legacy, try !Self.existing(at: legacy).isEmpty { return false }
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
