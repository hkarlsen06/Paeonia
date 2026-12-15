import Foundation

/// Only downloaded copies belong here. Upload and outbox folders may hold the
/// author's only copy. Never recurse, remove a directory, or touch staging files.
nonisolated enum MediaCacheRotation {
    static func didInstall(_ identity: EncryptionIdentity, encryption: PaeoniaEncryption) {
        guard identity.epochID != nil, identity.coupleID != nil, identity.partnerID != nil,
              (try? encryption.requireIdentity()) == identity else { return }
        Task.detached(priority: .utility) {
            guard (try? encryption.requireIdentity()) == identity else { return }
            let scope = MediaCacheScope(identity)
            PaeoniaImageMemoryCache.removeObsolete(for: scope)
            MemoryImageDecoding.removeObsolete(for: scope)
            sweep(identity, encryption: encryption, directories: [
                MemoryMediaImageDiskCache.defaultDirectoryURL(),
                DailyAnswerMediaImageService.defaultDirectoryURL(),
                VideoFileCache.defaultDirectoryURL(),
                FileProfilePhotoImageCache.defaultDirectoryURL(),
                FileGameDrawingStore.defaultDirectoryURL().appending(path: "downloads", directoryHint: .isDirectory),
            ])
        }
    }

    /// Rotation can land after the last check but before an atomic write or move.
    /// If the directory scan already passed us, remove this exact old copy here.
    static func publish(
        _ key: MediaCacheKey, to destination: URL, encryption: PaeoniaEncryption, write: () throws -> Void
    ) throws {
        let name = destination.lastPathComponent
        guard name == key.name || name == key.name + ".jpg" || name == key.name + ".mp4" else {
            throw ContentProtectionError.wrongContext
        }
        guard key.isCurrent(in: encryption) else { throw ContentProtectionError.revoked }
        try write()
        guard key.isCurrent(in: encryption) else {
            try? FileManager.default.removeItem(at: destination)
            throw ContentProtectionError.revoked
        }
    }

    static func sweep(_ identity: EncryptionIdentity, encryption: PaeoniaEncryption, directories: [URL]) {
        let scope = MediaCacheScope(identity)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey]
        for directory in directories {
            guard !Task.isCancelled, (try? encryption.requireIdentity()) == identity else { return }
            guard (try? directory.resourceValues(forKeys: [.isSymbolicLinkKey]))?.isSymbolicLink == false,
                  let files = try? FileManager.default.contentsOfDirectory(
                      at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
                  ) else { continue }
            for file in files where isObsolete(file.lastPathComponent, for: scope) {
                guard !Task.isCancelled, (try? encryption.requireIdentity()) == identity else { return }
                guard let flags = try? file.resourceValues(forKeys: keys), flags.isRegularFile == true,
                      flags.isSymbolicLink == false else { continue }
                try? FileManager.default.removeItem(at: file)
            }
        }
    }

    private static func isObsolete(_ name: String, for scope: MediaCacheScope) -> Bool {
        let parts = name.split(separator: ".", omittingEmptySubsequences: false)
        // Drawing stores already receive a digest, without a separate asset ID.
        if parts.count == 4, parts[3] == "pkdrawing" {
            return parts[1] == scope.owner.encryptionID && parts[2] != scope.session.encryptionID
                && UUID(uuidString: String(parts[0])) != nil && UUID(uuidString: String(parts[2])) != nil
        }
        guard parts.count == 4 || (parts.count == 5 && (parts[4] == "jpg" || parts[4] == "mp4")),
              parts[2] == scope.owner.encryptionID, parts[3] != scope.session.encryptionID else { return false }
        return [0, 1, 3].allSatisfy { UUID(uuidString: String(parts[$0])) != nil }
    }
}
