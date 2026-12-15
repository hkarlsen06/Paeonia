import Foundation

/// View-once playback copies, call motion renders and Photos exports are all disposable.
/// An accepted call clip moves to the durable draft directory before the app queues it.
nonisolated enum PrivateMediaWorkspace {
    private static let name = "PaeoniaPrivateMedia"

    static func directory(in temporary: URL = FileManager.default.temporaryDirectory) throws -> URL {
        let folder = temporary.appending(path: name, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: folder, withIntermediateDirectories: true, attributes: AppStoragePrivacy.completeAttributes
        )
        try protect(folder)
        return folder
    }

    static func protect(_ url: URL) throws {
        try FileManager.default.setAttributes(AppStoragePrivacy.completeAttributes, ofItemAtPath: url.path)
        try AppStoragePrivacy.excludeFromBackup(url)
    }

    static func viewOnceCopy(of source: URL, in temporary: URL = FileManager.default.temporaryDirectory) throws -> URL {
        try Task.checkCancellation()
        let copy = try directory(in: temporary)
            .appendingPathComponent("view-once-\(UUID().uuidString).\(source.pathExtension)")
        do {
            try FileManager.default.copyItem(at: source, to: copy)
            // copyItem preserves source attributes, including weaker protection.
            try protect(copy)
            try Task.checkCancellation()
            return copy
        } catch {
            try? FileManager.default.removeItem(at: copy)
            throw error
        }
    }

    static func purge(in temporary: URL = FileManager.default.temporaryDirectory) throws {
        let files = FileManager.default
        let folder = temporary.appending(path: name)
        if files.fileExists(atPath: folder.path) { try files.removeItem(at: folder) }
        // Previous builds left these directly in tmp if the process exited during playback.
        // Other UUID-named media in tmp may be owned by a picker or a pending upload.
        let prefix = "view-once-"
        let entries = try files.contentsOfDirectory(
            at: temporary, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey]
        )
        for url in entries where url.lastPathComponent.hasPrefix(prefix) {
            let id = url.deletingPathExtension().lastPathComponent.dropFirst(prefix.count)
            guard UUID(uuidString: String(id)) != nil else { continue }
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values.isRegularFile == true, values.isSymbolicLink == false else { continue }
            try files.removeItem(at: url)
        }
    }
}
