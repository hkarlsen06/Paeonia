import Foundation

/// A download never reuses another task's files, even for a second download of the same copy.
nonisolated final class DataExportWorkspace: Sendable {
    private static let root = URL.temporaryDirectory.appending(path: "PaeoniaExports", directoryHint: .isDirectory)
    #if os(macOS)
    // The host proofs run outside the iOS container. macOS can refuse iOS Data Protection
    // classes with NSFileWriteNoPermissionError even when the directory is writable.
    static let writeOptions: Data.WritingOptions = .withoutOverwriting
    #else
    static let writeOptions: Data.WritingOptions = [.withoutOverwriting, .completeFileProtection]
    #endif
    let directory: URL
    let staging: URL

    init() throws {
        directory = Self.root.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        staging = directory.appending(path: "Staging", directoryHint: .isDirectory)
        do {
            try Self.createDirectory(directory)
            try Self.createDirectory(staging)
        } catch {
            try? FileManager.default.removeItem(at: directory)
            throw error
        }
    }

    private static func createDirectory(_ url: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try protect(url)
    }

    static func protect(_ url: URL) throws {
        #if os(iOS)
        try FileManager.default.setAttributes([.protectionKey: FileProtectionType.complete], ofItemAtPath: url.path)
        #endif
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var destination = url
        try destination.setResourceValues(values)
    }

    static func newFile(_ url: URL) throws -> FileHandle {
        try Data().write(to: url, options: writeOptions)
        try protect(url)
        return try FileHandle(forWritingTo: url)
    }

    /// Covers an interrupted share sheet and files left by the old downloader.
    static func purge() throws {
        let files = FileManager.default
        if files.fileExists(atPath: root.path) { try files.removeItem(at: root) }
        for url in try files.contentsOfDirectory(at: .temporaryDirectory, includingPropertiesForKeys: nil)
        where url.lastPathComponent.hasPrefix("PaeoniaData-") {
            let suffix = url.lastPathComponent.dropFirst("PaeoniaData-".count)
            if UUID(uuidString: String(suffix)) != nil {
                try files.removeItem(at: url)
            }
        }
    }

    func remove() {
        try? FileManager.default.removeItem(at: directory)
    }

    deinit { remove() }
}

nonisolated struct DataExportReceipt: Sendable {
    let export: DataExport
    let workspace: DataExportWorkspace
    let files: [URL]
    let unavailable: Int
    let needsRecovery: Bool
    let identity: EncryptionIdentity?
    let generation: UInt64
}

nonisolated extension FileHandle {
    func exportBytes(count: Int) throws -> Data {
        guard count > 0, let data = try read(upToCount: count), data.count == count else {
            throw DataExportServiceError.integrity
        }
        return data
    }

    func readExport(
        count: Int,
        onChunk: (Data) throws -> Void
    ) throws {
        var remaining = count
        while remaining > 0 {
            try Task.checkCancellation()
            // FileHandle can retain each read until the surrounding task yields.
            // A local download may finish every part without yielding once.
            try autoreleasepool {
                let data = try exportBytes(count: min(remaining, 262_144))
                try onChunk(data)
                remaining -= data.count
            }
        }
    }
}
