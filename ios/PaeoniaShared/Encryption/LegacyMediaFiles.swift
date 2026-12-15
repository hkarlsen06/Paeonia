import AVFoundation
import CryptoKit
import Foundation

nonisolated extension LegacyMediaTicket {
    private func shareBinding(
        reference: EncryptedMediaReference, identity: EncryptionIdentity
    ) throws -> ContentBinding {
        guard source.shareProfile, let epoch = identity.epochID else { throw ContentProtectionError.wrongContext }
        let personal = reference.binding(audience: .personal)
        return ContentBinding(
            "media_share_profile_photo", object: personal.object,
            revision: "\(personal.revision):\(epoch.encryptionID)"
        )
    }

    func seal(_ original: URL, to destination: URL, encryption: PaeoniaEncryption) throws -> LegacyMediaReplacement {
        let identity = try encryption.requireIdentity()
        try source.validate(owner: identity)
        let fileKey = SymmetricKey(size: .bits256)
        let item = source.item
        let audience = try item.audience(personal: source.personal)
        let length = source.byteSize
        try EncryptedMediaStream.sealFile(
            original, to: destination, key: fileKey, context: item.context(plaintextLength: length),
            plaintextLength: length
        )
        let byteSize = try EncryptedMediaStream.ciphertextLength(for: length)
        let sha = try LegacyMediaDigest.file(destination, count: byteSize)
        let descriptor = EncryptedMedia.Descriptor(
            version: 1, key: fileKey.withUnsafeBytes { Data($0) }, length: length, metadata: source.metadata
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let encoded = try encoder.encode(descriptor)
        let binding = item.binding(byteSize: byteSize, sha256: sha, audience: audience)
        let sealed = try encryption.sealImported(encoded, for: binding)
        let reference = EncryptedMediaReference(
            item: item, byteSize: byteSize, sha256: sha, encryptedDescriptor: sealed
        )
        let shared = try source.shareProfile ? encryption.sealImported(
            encoded, for: shareBinding(reference: reference, identity: identity)
        ) : nil
        let description = try source.accessibilityText.map {
            try encryption.sealImported(Data($0.utf8), for: source.descriptionBinding(ticket: ticket))
        }
        let bounds = try source.geometry.map {
            try encryption.sealImported(encoder.encode($0), for: source.boundsScope.binding)
        }
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
        return LegacyMediaReplacement(
            byteSize: byteSize, sha256: sha, encryptedDescriptor: sealed, sharedDescriptor: shared,
            accessibilityText: description, sealedBounds: bounds
        )
    }

    /// A response from a previous attempt must be for exactly this file, this source's metadata
    /// and this approved installation. Verify both wrappers when a profile also goes to the partner.
    func verify(_ replacement: LegacyMediaReplacement, encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        try source.validate(owner: identity)
        let reference = replacement.reference(item: source.item)
        let audience = try source.item.audience(personal: source.personal)
        guard try encryption.inspect(replacement.encryptedDescriptor).binding == reference.binding(audience: audience),
              try EncryptedMedia.metadata(reference: reference, encryption: encryption) == source.metadata,
              try EncryptedMediaStream.ciphertextLength(for: source.byteSize) == replacement.byteSize,
              source.shareProfile == (replacement.sharedDescriptor != nil),
              (source.accessibilityText != nil) == (replacement.accessibilityText != nil),
              (source.geometry != nil) == (replacement.sealedBounds != nil) else {
            throw ContentProtectionError.wrongContext
        }
        for wire in [replacement.encryptedDescriptor, replacement.sharedDescriptor,
                     replacement.accessibilityText, replacement.sealedBounds].compactMap({ $0 }) {
            let header = try encryption.inspect(wire)
            guard header.imported, header.device == identity.deviceID, header.author == identity.userID else {
                throw ContentProtectionError.wrongContext
            }
        }
        if let shared = replacement.sharedDescriptor {
            let primary = try encryption.open(
                replacement.encryptedDescriptor, for: reference.binding(audience: .personal), author: identity.userID
            )
            let partner = try encryption.open(
                shared, for: shareBinding(reference: reference, identity: identity), author: identity.userID
            )
            guard primary == partner else { throw ContentProtectionError.wrongContext }
        }
        try verifyPresentation(replacement, author: identity.userID, encryption: encryption)
    }

    private func verifyPresentation(
        _ replacement: LegacyMediaReplacement, author: UUID, encryption: PaeoniaEncryption
    ) throws {
        if let description = replacement.accessibilityText {
            let clear = try encryption.openText(
                description, for: source.descriptionBinding(ticket: ticket), author: author
            )
            guard clear.utf8.elementsEqual((source.accessibilityText ?? "").utf8) else {
                throw LegacyMediaError.verificationFailed
            }
        }
        if let bounds = replacement.sealedBounds {
            let sealed = SealedWidgetBounds(sealed: bounds, accessibilityText: replacement.accessibilityText)
            let opened = try sealed.open(scope: source.boundsScope, encryption: encryption)
            guard opened.geometry == source.geometry else { throw LegacyMediaError.verificationFailed }
        }
    }

    @concurrent
    func checkOriginal(_ file: URL) async throws {
        guard try LegacyMediaDigest.file(file, count: source.byteSize) == source.sha256 else {
            throw LegacyMediaError.verificationFailed
        }
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let bytes = try source.item.mediaType == "image"
                ? Data(contentsOf: file, options: .mappedIfSafe)
                : EncryptedMediaStream.readExactly(min(256, source.byteSize), from: handle)
            try source.metadata.validateContents(bytes, for: source.item)
            try await checkPlayback(file)
        } catch ContentProtectionError.malformed {
            throw LegacyMediaError.unsupported
        } catch let error as AVError where error.code == .fileFormatNotRecognized || error.code == .fileFailedToParse {
            throw LegacyMediaError.unsupported
        }
    }

    /// Verify the downloaded replacement from storage, never just our own staged copy.
    @concurrent
    func checkDownload(
        _ ciphertext: URL, against original: URL, value: LegacyMediaReplacement, encryption: PaeoniaEncryption
    ) async throws {
        try verify(value, encryption: encryption)
        let opened = original.deletingLastPathComponent().appending(path: UUID().uuidString)
            .appendingPathExtension(source.metadata.fileExtension)
        defer { try? FileManager.default.removeItem(at: opened) }
        let metadata = try EncryptedMedia.openFile(
            ciphertext, to: opened, reference: value.reference(item: source.item), encryption: encryption
        )
        guard metadata == source.metadata else { throw LegacyMediaError.verificationFailed }
        try LegacyMediaDigest.compare(original, opened, count: source.byteSize)
        try await checkPlayback(opened)
    }

    private func checkPlayback(_ file: URL) async throws {
        switch source.item.mediaType {
        case "video":
            try await EncryptedMediaPlayback.validateVideo(at: file, metadata: source.metadata, for: source.item)
        case "voice":
            try EncryptedMediaPlayback.validateVoice(
                Data(contentsOf: file, options: .alwaysMapped), durationMs: source.metadata.durationMs
            )
        case "drawing_payload":
            let contents = try Data(contentsOf: file, options: .mappedIfSafe)
            do {
                try EncryptedMediaPlayback.validateDrawing(contents)
            } catch {
                // PencilKit failed to parse these authenticated local bytes.
                throw ContentProtectionError.malformed
            }
        default:
            break
        }
    }
}

/// Reserve once per ticket and atomically persist the encrypted file with its envelopes.
/// A crash after POST can retry the same bytes. A crash after stage resumes from the server.
actor LegacyMediaStaging {
    static let shared = LegacyMediaStaging(directory: URL.cachesDirectory.appending(path: "LegacyMedia"))
    #if os(macOS)
    private static let writeOptions: Data.WritingOptions = .atomic
    #else
    private static let writeOptions: Data.WritingOptions = [.atomic, .completeFileProtection]
    #endif
    private let directory: URL

    init(directory: URL) { self.directory = directory }

    nonisolated struct Pending: Sendable {
        let replacement: LegacyMediaReplacement
        let file: URL
        let storageID: String?
    }

    func prepare(_ ticket: LegacyMediaTicket, original: URL, encryption: PaeoniaEncryption) throws -> Pending {
        let folder = directory.appending(path: ticket.ticket.encryptionID, directoryHint: .isDirectory)
        let file = folder.appending(path: "ciphertext")
        if FileManager.default.fileExists(atPath: folder.path) {
            let pending = try JSONDecoder().decode(
                LegacyMediaReplacement.self, from: Data(contentsOf: folder.appending(path: "receipt"))
            )
            try ticket.verify(pending, encryption: encryption)
            guard try LegacyMediaDigest.file(file, count: pending.byteSize) == pending.sha256 else {
                throw LegacyMediaError.verificationFailed
            }
            let saved = try? String(contentsOf: folder.appending(path: "uploaded"), encoding: .utf8)
            return Pending(replacement: pending, file: file, storageID: saved)
        }
        let scratch = directory.appending(path: ".\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(
            at: scratch, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: scratch) }
        let pending = try ticket.seal(original, to: scratch.appending(path: "ciphertext"), encryption: encryption)
        try ticket.verify(pending, encryption: encryption)
        let receipt = scratch.appending(path: "receipt")
        try JSONEncoder().encode(pending).write(to: receipt, options: Self.writeOptions)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: scratch, to: folder)
        return Pending(replacement: pending, file: file, storageID: nil)
    }

    func remember(_ storageID: String, for ticket: UUID) throws {
        let file = directory.appending(path: ticket.encryptionID).appending(path: "uploaded")
        try Data(storageID.utf8).write(to: file, options: Self.writeOptions)
    }

    func remove(_ ticket: UUID) {
        try? FileManager.default.removeItem(at: directory.appending(path: ticket.encryptionID))
    }

    func sweep() {
        let cutoff = Date().addingTimeInterval(-3_600)
        guard let folders = try? FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.contentModificationDateKey]
        ) else { return }
        for folder in folders {
            if let date = try? folder.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
               date < cutoff { try? FileManager.default.removeItem(at: folder) }
        }
    }
}
