import CryptoKit
import Foundation
import UIKit

/// One local message with an attachment. The sender is gone by the time the example appears.
nonisolated struct EncryptionIllustration: Sendable {
    struct Sample: Equatable, Sendable {
        let note: String
        let photo: Data
    }

    struct Packet: Sendable {
        let note: String
        let photo: EncryptedMedia.Upload
    }

    enum Key {
        case matching
        case different
    }

    enum Outcome: Equatable {
        case opened(Sample)
        case rejected
    }

    let sample: Sample
    let packet: Packet
    /// The note's whole ciphertext, without its nonce or tag.
    let noteCipher: Data
    /// The first encrypted bytes of the photo, after the stream header.
    let photoCipher: Data
    var noteExcerpt: String { noteCipher.base64EncodedString() }
    var photoExcerpt: String { photoCipher.prefix(12).base64EncodedString() }

    private let binding: ContentBinding
    private let item: MediaFileIdentity
    private let recipient: PaeoniaEncryption
    private let different: PaeoniaEncryption

    init(sample: Sample, metadata: EncryptedMediaMetadata) throws {
        let sender = Device()
        let receiver = Device()
        let couple = UUID()
        let epoch = UUID()
        let key = SymmetricKey(size: .bits256)
        let source = sender.session(with: receiver, couple: couple, epoch: epoch, key: key)
        defer { source.lock() }
        item = MediaFileIdentity(
            id: UUID(), ownerUserID: sender.user, parentID: UUID(), reserveOperationID: UUID(),
            purpose: "thread_media", mediaType: "image"
        )
        binding = ContentBinding("thread_body", object: item.parentID.encryptionID, revision: UUID().encryptionID)
        self.sample = sample
        packet = try Packet(
            note: source.sealText(sample.note, for: binding),
            photo: EncryptedMedia.seal(
                sample.photo, metadata: metadata, item: item, audience: .gated, encryption: source
            )
        )

        // Skip the note's nonce and the stream header to show only encrypted content.
        let body = try AES.GCM.SealedBox(combined: ContentCipher(packet.note).payload)
        noteCipher = Data(body.ciphertext)
        let photoBody = packet.photo.data.dropFirst(EncryptedMediaStream.headerRange.count)
        photoCipher = Data(photoBody.prefix(Self.photoBytesShown))

        recipient = receiver.session(with: sender, couple: couple, epoch: epoch, key: key)
        // Keep the identity and signer valid so the other key reaches authentication.
        different = receiver.session(with: sender, couple: couple, epoch: epoch, key: SymmetricKey(size: .bits256))
    }

    /// Enough of the photo's bytes for one square each in a 12 by 12 grid.
    static let photoBytesShown = 144

    func open(_ packet: Packet, using key: Key) throws -> Outcome {
        guard packet.photo.reference.item == item else { throw ContentProtectionError.wrongContext }
        func note(_ keys: PaeoniaEncryption) throws -> String {
            try keys.openText(packet.note, for: binding, author: item.ownerUserID)
        }
        func photo(_ keys: PaeoniaEncryption) throws -> Data {
            try EncryptedMedia.open(packet.photo.data, reference: packet.photo.reference, encryption: keys)
        }
        switch key {
        case .matching:
            let opened = try Sample(note: note(recipient), photo: photo(recipient))
            guard opened.note.utf8.elementsEqual(sample.note.utf8), opened.photo == sample.photo else {
                throw ContentProtectionError.malformed
            }
            return .opened(opened)
        case .different:
            try requireRejection { _ = try note(different) }
            try requireRejection { _ = try photo(different) }
            return .rejected
        }
    }

    func clear() {
        recipient.lock()
        different.lock()
    }

    private func requireRejection(_ attempt: () throws -> Void) throws {
        do {
            try attempt()
            throw ContentProtectionError.unverified
        } catch CryptoKitError.authenticationFailure {
            return
        }
    }

    private struct Device {
        let user = UUID()
        let device = UUID()
        let archive = UUID()
        let archiveKey = SymmetricKey(size: .bits256)
        let signingKey = P256.Signing.PrivateKey()

        var signer: VerifiedSigner {
            VerifiedSigner(author: user, archive: archive, key: signingKey.publicKey)
        }

        func session(with partner: Device, couple: UUID, epoch: UUID, key: SymmetricKey) -> PaeoniaEncryption {
            let encryption = PaeoniaEncryption.inMemory()
            encryption.install(EncryptionSession(
                identity: EncryptionIdentity(
                    userID: user, deviceID: device, coupleID: couple, partnerID: partner.user, epochID: epoch
                ),
                archiveID: archive, archiveKey: archiveKey, signingKey: signingKey,
                archives: [archive: archiveKey], epochs: [epoch: key],
                signers: [device: signer, partner.device: partner.signer]
            ))
            return encryption
        }
    }
}

extension EncryptionIllustration {
    /// The note and the photo before anything is encrypted.
    struct Bundled {
        let sample: Sample
        let metadata: EncryptedMediaMetadata
        let image: UIImage
    }

    @MainActor static func bundledSample(locale: Locale) throws -> Bundled {
        let flower = UIImage(resource: .gameHubPeony)
        guard let image = flower.cgImage, let photo = flower.pngData() else {
            throw ContentProtectionError.malformed
        }
        var note = LocalizedStringResource.encryptionIllustrationSampleNote
        note.locale = locale
        return Bundled(
            sample: Sample(note: String(localized: note), photo: photo),
            metadata: EncryptedMediaMetadata(
                mimeType: "image/png", fileExtension: "png", width: image.width, height: image.height
            ),
            image: flower
        )
    }

    @MainActor static func bundled(locale: Locale) throws -> Self {
        let bundled = try bundledSample(locale: locale)
        return try Self(sample: bundled.sample, metadata: bundled.metadata)
    }
}
