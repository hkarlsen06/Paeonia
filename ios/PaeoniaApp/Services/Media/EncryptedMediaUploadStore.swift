import Foundation

/// Public identifiers only. A saved reservation cannot resume under a different
/// account, installation or relationship key.
nonisolated struct MediaUploadContext: Codable, Equatable, Sendable {
    let item: MediaFileIdentity
    let audience: ContentAudience
    let deviceID: UUID
    let coupleID: UUID?
    let epochID: UUID?

    func validate(using encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        guard item.ownerUserID == identity.userID,
              try item.audience(personal: coupleID == nil) == audience else {
            throw ContentProtectionError.wrongContext
        }
        if let coupleID {
            guard identity.coupleID == coupleID, let epochID, let current = identity.epochID else {
                throw ContentProtectionError.revoked
            }
            if current != epochID {
                guard PaeoniaEncryption.pendingIdentity == identity else { throw ContentProtectionError.revoked }
                throw RotationRequired(previousEpoch: epochID)
            }
        }
        guard deviceID == identity.deviceID else { throw ContentProtectionError.wrongContext }
    }
}

/// Commit ciphertext and its signed descriptor together before handing a URL to the network.
/// A restart after a lost POST can resend identical bytes, even with a fresh storage URL.
actor EncryptedMediaUploadStore {
    static let shared = EncryptedMediaUploadStore(directory: applicationDirectory, transfers: .shared)
    static let applicationDirectory = URL.applicationSupportDirectory
        .appending(path: "EncryptedMediaUploads", directoryHint: .isDirectory)

    struct Prepared: Sendable {
        let reference: EncryptedMediaReference
        let url: URL
    }

    private let directory: URL
    /// What iOS is sending from this folder.
    private let transfers: UploadTransfers?
    private var jobs: [URL: Task<Prepared, any Error>] = [:]
    private var touched: Set<UUID> = []
    private var purging = false

    init(directory: URL, transfers: UploadTransfers? = nil) {
        self.directory = directory
        self.transfers = transfers
    }

    func prepare(
        _ data: Data, metadata: EncryptedMediaMetadata, context: MediaUploadContext, encryption: PaeoniaEncryption
    ) async throws -> Prepared {
        try Task.checkCancellation()
        guard !purging else { throw CancellationError() }
        try context.validate(using: encryption)
        let folder = location(for: context.item)
        touched.insert(context.item.id)
        // Serialize only attempts for this reservation. A large movie must not block another
        // file, a privacy purge, or a redraw of a finalized widget receipt.
        let previous = jobs[folder]
        // A detached task would drop the pinned account and receipt authorization.
        let task = Task {
            _ = await previous?.result
            try Task.checkCancellation()
            return try await self.stage(
                data, metadata: metadata, context: context, encryption: encryption, folder: folder
            )
        }
        jobs[folder] = task
        defer { if jobs[folder] == task { jobs[folder] = nil } }
        return try await withTaskCancellationHandler {
            let prepared = try await task.value
            try Task.checkCancellation()
            guard !purging, !task.isCancelled else { throw CancellationError() }
            try context.validate(using: encryption)
            return prepared
        } onCancel: { task.cancel() }
    }

    @concurrent
    private nonisolated func stage(
        _ data: Data, metadata: EncryptedMediaMetadata, context: MediaUploadContext, encryption: PaeoniaEncryption,
        folder: URL
    ) async throws -> Prepared {
        try context.validate(using: encryption)
        let file = folder.appending(path: "ciphertext")
        let existing = FileManager.default.fileExists(atPath: folder.path)
        if existing {
            let reference = try read(folder, item: context.item, encryption: encryption)
            try EncryptedMedia.verifyRetry(
                file, reference: reference, data: data, metadata: metadata, encryption: encryption
            )
            try context.validate(using: encryption)
            if try !context.needsFreshFile(reference, using: encryption) {
                return Prepared(reference: reference, url: file)
            }
        }
        let scratch = try stagingDirectory(for: folder)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let reference = try EncryptedMedia.sealFile(
            .init(data: data, metadata: metadata), to: scratch.appending(path: "ciphertext"),
            item: context.item, audience: context.audience, encryption: encryption
        )
        try JSONEncoder().encode(reference).write(
            to: scratch.appending(path: "reference"), options: .completeFileProtectionUntilFirstUserAuthentication
        )
        try Task.checkCancellation()
        try context.validate(using: encryption)
        if existing {
            _ = try FileManager.default.replaceItemAt(folder, withItemAt: scratch)
        } else {
            try FileManager.default.moveItem(at: scratch, to: folder)
        }
        return Prepared(reference: reference, url: file)
    }

    func widgetReference(mediaAssetID: UUID, encryption: PaeoniaEncryption) throws -> EncryptedMediaReference {
        let identity = try encryption.requireIdentity()
        guard !purging else { throw CancellationError() }
        let folder = location(owner: identity.userID, id: mediaAssetID)
        touched.insert(mediaAssetID)
        let reference = try read(folder, item: nil, encryption: encryption)
        guard reference.item.id == mediaAssetID, reference.item.ownerUserID == identity.userID,
              reference.item.purpose == "widget_drawing_payload" else {
            throw ContentProtectionError.wrongContext
        }
        return reference
    }

    func finalized(_ item: MediaFileIdentity) {
        // Pending parents can still need these bytes after a key change.
        // The next launch's orphan sweep keeps only still-queued reservations.
        guard PaeoniaEncryption.pendingIdentity?.userID != item.ownerUserID else { return }
        let folder = location(for: item)
        // The widget's separate, retryable publication also needs the ciphertext size and hash.
        let completed = item.purpose == "widget_drawing_payload" ? folder.appending(path: "ciphertext") : folder
        try? FileManager.default.removeItem(at: completed)
    }

    func discardWidgetReceipt(_ item: MediaFileIdentity) {
        guard item.purpose == "widget_drawing_payload" else { return }
        try? FileManager.default.removeItem(at: location(for: item))
    }

    func removeAll() async throws {
        purging = true
        defer { purging = false }
        let active = Array(jobs.values)
        for task in active { task.cancel() }
        for task in active { _ = await task.result }
        // Nothing may keep sending a file that is about to be deleted.
        await transfers?.cancelAll()
        touched.removeAll()
        if FileManager.default.fileExists(atPath: directory.path) {
            try FileManager.default.removeItem(at: directory)
        }
    }

    /// Only another launch can abandon a staged file. A task from this launch may already
    /// be posting it even after its preparation job has left the map.
    func sweepCandidates(owner: UUID, before cutoff: Date) -> [MediaFileIdentity] {
        guard !purging else { return [] }
        let base = directory.appending(path: owner.encryptionID, directoryHint: .isDirectory)
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .contentModificationDateKey]
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: base, includingPropertiesForKeys: Array(keys)
        ) else { return [] }
        return entries.compactMap { folder in
            guard let values = try? folder.resourceValues(forKeys: keys),
                  values.isDirectory == true, values.isSymbolicLink != true,
                  let date = values.contentModificationDate, date < cutoff else { return nil }
            let name = folder.lastPathComponent
            if name == ".staging" || name.hasPrefix(".staging-") {
                if jobs.isEmpty { try? FileManager.default.removeItem(at: folder) }
                return nil
            }
            guard let id = UUID(uuidString: name), !touched.contains(id),
                  let media = try? JSONDecoder().decode(
                    EncryptedMediaReference.self, from: Data(contentsOf: folder.appending(path: "reference"))
                  ), media.item.id == id, media.item.ownerUserID == owner else { return nil }
            return media.item
        }
    }

    func discardAbandoned(_ items: [MediaFileIdentity]) {
        guard !purging else { return }
        for item in items {
            let folder = location(for: item)
            guard !touched.contains(item.id), jobs[folder] == nil else { continue }
            try? FileManager.default.removeItem(at: folder)
        }
    }

    private nonisolated func read(
        _ folder: URL, item: MediaFileIdentity?, encryption: PaeoniaEncryption
    ) throws -> EncryptedMediaReference {
        let bytes = try Data(contentsOf: folder.appending(path: "reference"))
        let reference = try JSONDecoder().decode(EncryptedMediaReference.self, from: bytes)
        guard item == nil || item == reference.item else { throw ContentProtectionError.conflictingRevision }
        if item == nil { _ = try EncryptedMedia.metadata(reference: reference, encryption: encryption) }
        return reference
    }

    private nonisolated func stagingDirectory(for folder: URL) throws -> URL {
        let owner = folder.deletingLastPathComponent()
        var root = directory
        try FileManager.default.createDirectory(at: owner, withIntermediateDirectories: true)
        if try root.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup != true {
            var flags = URLResourceValues()
            flags.isExcludedFromBackup = true
            try root.setResourceValues(flags)
        }
        let staging = owner.appending(path: ".staging-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false)
        return staging
    }

    private func location(for item: MediaFileIdentity) -> URL {
        location(owner: item.ownerUserID, id: item.id)
    }

    private func location(owner: UUID, id: UUID) -> URL {
        Self.folder(in: directory, owner: owner, id: id)
    }

    /// Where one file lies, sealed, with its reference and the note about its transfer.
    static func folder(in directory: URL, owner: UUID, id: UUID) -> URL {
        directory.appending(path: owner.encryptionID, directoryHint: .isDirectory)
            .appending(path: id.encryptionID, directoryHint: .isDirectory)
    }
}
