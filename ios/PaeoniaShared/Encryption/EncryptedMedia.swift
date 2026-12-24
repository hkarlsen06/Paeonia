import CryptoKit
import Foundation

package nonisolated enum EncryptedMedia {
    package static let mimeType = "application/octet-stream"
    package static let fileExtension = "bin"

    struct Descriptor: Codable {
        let version: Int
        let key: Data
        let length: Int
        let metadata: EncryptedMediaMetadata

        func validate(for reference: EncryptedMediaReference) throws {
            guard version == 1, key.count == 32 else { throw ContentProtectionError.malformed }
            try metadata.validate(for: reference.item, length: length)
            guard try EncryptedMediaStream.ciphertextLength(for: length) == reference.byteSize else {
                throw ContentProtectionError.malformed
            }
        }
    }

    package static func seal(
        _ data: Data, metadata: EncryptedMediaMetadata, item: MediaFileIdentity, audience: ContentAudience,
        encryption: PaeoniaEncryption
    ) throws -> Upload {
        var ciphertext = Data()
        let file = Plaintext(data: data, metadata: metadata)
        let reference = try seal(file, item: item, audience: audience, encryption: encryption) {
            ciphertext = try EncryptedMediaStream.seal(data, key: $0, context: $1)
            return SHA256.hash(data: ciphertext)
        }
        return Upload(reference: reference, data: ciphertext)
    }

    package static func sealFile(
        _ file: Plaintext, to destination: URL, item: MediaFileIdentity, audience: ContentAudience,
        encryption: PaeoniaEncryption
    ) throws -> EncryptedMediaReference {
        try seal(file, item: item, audience: audience, encryption: encryption) {
            try EncryptedMediaStream.seal(file.data, to: destination, key: $0, context: $1)
        }
    }

    private static func seal(
        _ file: Plaintext, item: MediaFileIdentity, audience: ContentAudience, encryption: PaeoniaEncryption,
        write: (SymmetricKey, Data) throws -> SHA256.Digest
    ) throws -> EncryptedMediaReference {
        let data = file.data
        let metadata = file.metadata
        let signer = try encryption.requireIdentity()
        guard signer.userID == item.ownerUserID, try item.audience(personal: audience == .personal) == audience else {
            throw ContentProtectionError.wrongContext
        }
        try metadata.validate(for: item, length: data.count)
        try metadata.validateContents(data, for: item)
        let key = SymmetricKey(size: .bits256)
        let size = try EncryptedMediaStream.ciphertextLength(for: data.count)
        let digest = try write(key, item.context(plaintextLength: data.count)).paeoniaHexString
        let binding = item.binding(byteSize: size, sha256: digest, audience: audience)
        let descriptor = Descriptor(version: 1, key: key.encryptionBytes, length: data.count, metadata: metadata)
        let wire = try encryption.seal(JSONEncoder().encode(descriptor), for: binding)
        guard try encryption.requireIdentity() == signer else { throw ContentProtectionError.revoked }
        return EncryptedMediaReference(item: item, byteSize: size, sha256: digest, encryptedDescriptor: wire)
    }

    package static func open(
        _ data: Data, reference: EncryptedMediaReference, encryption: PaeoniaEncryption
    ) throws -> Data {
        let descriptor = try verified(reference, encryption: encryption)
        return try open(data, reference: reference, descriptor: descriptor)
    }

    package static func metadata(
        reference: EncryptedMediaReference, encryption: PaeoniaEncryption
    ) throws -> EncryptedMediaMetadata {
        try verified(reference, encryption: encryption).metadata
    }

    package static func openFile(
        _ source: URL, to destination: URL, reference: EncryptedMediaReference, encryption: PaeoniaEncryption
    ) throws -> EncryptedMediaMetadata {
        let descriptor = try verified(reference, encryption: encryption)
        try openFile(source, to: destination, reference: reference, descriptor: descriptor)
        return descriptor.metadata
    }

    package static func metadataForExport(
        reference: EncryptedMediaReference, requester: UUID, encryption: PaeoniaEncryption = .shared
    ) throws -> EncryptedMediaMetadata {
        try verified(reference, encryption: encryption, requester: requester).metadata
    }

    package static func openForExport(
        _ data: Data, reference: EncryptedMediaReference, requester: UUID, encryption: PaeoniaEncryption = .shared
    ) throws -> (data: Data, metadata: EncryptedMediaMetadata) {
        let descriptor = try verified(reference, encryption: encryption, requester: requester)
        return (try open(data, reference: reference, descriptor: descriptor), descriptor.metadata)
    }

    package static func openForExport(
        _ source: URL, to destination: URL, reference: EncryptedMediaReference,
        requester: UUID, encryption: PaeoniaEncryption = .shared
    ) throws -> EncryptedMediaMetadata {
        let descriptor = try verified(reference, encryption: encryption, requester: requester)
        try openFile(source, to: destination, reference: reference, descriptor: descriptor)
        return descriptor.metadata
    }

    /// Stream only verified segments to an unpublished ZIP. The consumer must discard the
    /// entry on any error, including a final digest mismatch, media validation or revocation.
    package static func openForExport(
        _ entry: EncryptedMediaStream.Entry, reference: EncryptedMediaReference, requester: UUID,
        encryption: PaeoniaEncryption, write: (Data) throws -> Void
    ) throws {
        guard reference.byteSize == entry.byteCount else { throw ContentProtectionError.malformed }
        let identity = try encryption.requireIdentity()
        let descriptor = try verified(reference, encryption: encryption, requester: requester)
        let item = reference.item
        // ImageIO needs all frames to validate dimensions. The signed type limits images to
        // 10 MiB. Video and voice only need the first box, and drawings need a nonempty payload.
        let isImage = item.mediaType == "image"
        var image = Data()
        var written = 0
        let digest = try EncryptedMediaStream.openEntry(
            entry, key: SymmetricKey(data: descriptor.key), context: item.context(plaintextLength: descriptor.length),
            plaintextLength: descriptor.length
        ) { segment in
            guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
            if isImage {
                image.append(segment)
            } else if written == 0 {
                try descriptor.metadata.validateContents(segment, for: item)
            }
            try write(segment)
            written += segment.count
        }
        guard digest.paeoniaHexString == reference.sha256, written == descriptor.length else {
            throw ContentProtectionError.malformed
        }
        if isImage { try descriptor.metadata.validateContents(image, for: item) }
        try Task.checkCancellation()
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
    }

    /// Rewrap the small personal descriptor only. The original file and the personal
    /// wrapping stay untouched, so an author can export after losing a relationship key.
    package static func transfer(
        _ reference: EncryptedMediaReference, encryption: PaeoniaEncryption, fromListing: Bool = false
    ) throws -> String {
        let identity = try encryption.requireIdentity()
        guard let epoch = identity.epochID, identity.userID == reference.item.ownerUserID,
              try encryption.inspect(reference.encryptedDescriptor).binding.audience == .personal else {
            throw ContentProtectionError.wrongContext
        }
        let descriptor = try verified(reference, encryption: encryption)
        let binding = reference.transferBinding(epoch: epoch)
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(descriptor)
        let result = try fromListing
            ? encryption.sealGrant(data, for: binding)
            : encryption.seal(data, for: binding)
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
        return result
    }

    private static func verified(
        _ reference: EncryptedMediaReference, encryption: PaeoniaEncryption, requester: UUID? = nil
    ) throws -> Descriptor {
        try reference.validate()
        let wire = reference.encryptedDescriptor
        let header = try encryption.inspect(wire)
        let item = reference.item
        let audience = try item.audience(personal: header.binding.audience == .personal)
        let binding: ContentBinding
        if header.binding.kind.hasPrefix("media_share_") {
            guard let epoch = header.epoch, item.purpose == "profile_photo" || item.purpose == "widget_drawing_payload"
            else { throw ContentProtectionError.wrongContext }
            binding = reference.transferBinding(epoch: epoch)
        } else {
            binding = reference.binding(audience: audience)
        }
        guard header.author == item.ownerUserID, header.binding == binding else {
            throw ContentProtectionError.wrongContext
        }
        let data: Data
        if let requester {
            guard requester == item.ownerUserID else { throw ContentProtectionError.wrongContext }
            data = try encryption.openForExport(wire, requester: requester)
        } else {
            data = try encryption.open(wire, for: binding, author: item.ownerUserID)
        }
        guard data.count <= 1_024 else { throw ContentProtectionError.malformed }
        let descriptor = try JSONDecoder().decode(Descriptor.self, from: data)
        try descriptor.validate(for: reference)
        return descriptor
    }

    private static func open(_ data: Data, reference: EncryptedMediaReference, descriptor: Descriptor) throws -> Data {
        try verifyDigest(data, reference: reference)
        let clear = try EncryptedMediaStream.open(
            data, key: SymmetricKey(data: descriptor.key),
            context: reference.item.context(plaintextLength: descriptor.length),
            plaintextLength: descriptor.length
        )
        try descriptor.metadata.validateContents(clear, for: reference.item)
        try Task.checkCancellation()
        return clear
    }

    private static func openFile(
        _ source: URL, to destination: URL, reference: EncryptedMediaReference, descriptor: Descriptor
    ) throws {
        let size = try FileManager.default.attributesOfItem(atPath: source.path)[.size] as? NSNumber
        guard size?.intValue == reference.byteSize else { throw ContentProtectionError.malformed }
        let temporary = destination.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).media")
        defer { try? FileManager.default.removeItem(at: temporary) }
        let digest = try EncryptedMediaStream.openFile(
            source, to: temporary, key: SymmetricKey(data: descriptor.key),
            context: reference.item.context(plaintextLength: descriptor.length), plaintextLength: descriptor.length
        )
        guard digest.paeoniaHexString == reference.sha256 else { throw ContentProtectionError.malformed }
        let clear: Data
        if reference.item.mediaType == "image" {
            clear = try Data(contentsOf: temporary, options: .mappedIfSafe)
        } else {
            // A drawing needs a non-empty payload. Movie and voice headers are at most 256 bytes.
            let handle = try FileHandle(forReadingFrom: temporary)
            defer { try? handle.close() }
            clear = try EncryptedMediaStream.readExactly(min(descriptor.length, 256), from: handle)
        }
        try descriptor.metadata.validateContents(clear, for: reference.item)
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: temporary, to: destination)
    }

    static func verifyDigest(_ data: Data, reference: EncryptedMediaReference) throws {
        try Task.checkCancellation()
        guard data.count == reference.byteSize, SHA256.hash(data: data).paeoniaHexString == reference.sha256 else {
            throw ContentProtectionError.malformed
        }
    }

    /// Authenticate a persisted retry and compare the input in pieces, without storing
    /// any digest of the original file or allocating a second full video.
    package static func verifyRetry(
        _ file: URL, reference: EncryptedMediaReference, data: Data, metadata: EncryptedMediaMetadata,
        encryption: PaeoniaEncryption
    ) throws {
        let descriptor = try verified(reference, encryption: encryption)
        guard metadata == descriptor.metadata, data.count == descriptor.length else {
            throw ContentProtectionError.conflictingRevision
        }
        let input = try FileHandle(forReadingFrom: file)
        defer { try? input.close() }
        guard try input.seekToEnd() == reference.byteSize else { throw ContentProtectionError.malformed }
        try input.seek(toOffset: 0)
        var offset = data.startIndex
        let digest = try EncryptedMediaStream.openEntry(
            .init(input: input, byteCount: reference.byteSize), key: SymmetricKey(data: descriptor.key),
            context: reference.item.context(plaintextLength: data.count), plaintextLength: data.count
        ) { actual in
            let next = offset + actual.count
            guard next <= data.endIndex, actual == data[offset..<next] else {
                throw ContentProtectionError.conflictingRevision
            }
            offset = next
        }
        guard offset == data.endIndex, digest.paeoniaHexString == reference.sha256 else {
            throw ContentProtectionError.malformed
        }
    }
}

nonisolated extension EncryptedMedia {
    package struct Upload: Sendable {
        package let reference: EncryptedMediaReference
        package let data: Data

        package init(reference: EncryptedMediaReference, data: Data) {
            self.reference = reference
            self.data = data
        }
    }

    package struct Plaintext: Sendable {
        package let data: Data
        package let metadata: EncryptedMediaMetadata

        package init(data: Data, metadata: EncryptedMediaMetadata) {
            self.data = data
            self.metadata = metadata
        }
    }
}

nonisolated private extension EncryptedMediaReference {
    func transferBinding(epoch: UUID) -> ContentBinding {
        let original = binding(audience: .personal)
        return ContentBinding("media_share_\(item.purpose)", object: original.object,
                              revision: "\(original.revision):\(epoch.encryptionID)")
    }
}
