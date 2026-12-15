import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct EncryptionIllustrationTests {
    @Test(arguments: ["en", "nb"])
    func theMatchingKeyOpensBothPartsByteForByte(_ language: String) throws {
        let example = try EncryptionIllustration.bundled(locale: Locale(identifier: language))
        let packet = example.packet
        #expect(!packet.note.contains(example.sample.note))
        #expect(!packet.photo.data.contains(example.sample.photo))
        let noteBytes = try #require(Data(base64Encoded: example.noteExcerpt))
        let photoBytes = try #require(Data(base64Encoded: example.photoExcerpt))
        #expect(try ContentCipher(packet.note).payload.contains(noteBytes))
        #expect(packet.photo.data.dropFirst(EncryptedMediaStream.headerRange.count).contains(photoBytes))
        #expect(try example.open(packet, using: .different) == .rejected)
        guard case let .opened(opened) = try example.open(packet, using: .matching) else {
            Issue.record("The matching key failed after trying another key.")
            return
        }
        #expect(Data(opened.note.utf8) == Data(example.sample.note.utf8))
        #expect(opened.photo == example.sample.photo)
    }

    @Test func startingOverChangesBothExcerptsAndRejectsSubstitution() throws {
        let first = try EncryptionIllustration.bundled(locale: .current)
        let second = try EncryptionIllustration.bundled(locale: .current)
        #expect(first.sample == second.sample)
        #expect(first.noteExcerpt != second.noteExcerpt)
        #expect(first.photoExcerpt != second.photoExcerpt)
        #expect(first.packet.photo.data != second.packet.photo.data)
        #expect(throws: ContentProtectionError.wrongContext) {
            try first.open(.init(note: second.packet.note, photo: first.packet.photo), using: .matching)
        }
        #expect(throws: ContentProtectionError.wrongContext) {
            try first.open(.init(note: first.packet.note, photo: second.packet.photo), using: .matching)
        }
    }

    @Test func damagedSignaturesAreNeverShownAsAKeyMismatch() throws {
        let example = try EncryptionIllustration.bundled(locale: .current)
        let packet = example.packet
        let photo = packet.photo
        var bytes = photo.data
        bytes[bytes.count - 1] ^= 1
        let corrupted = EncryptedMedia.Upload(reference: photo.reference, data: bytes)
        #expect(throws: ContentProtectionError.malformed) {
            try example.open(.init(note: packet.note, photo: corrupted), using: .matching)
        }

        let reference = photo.reference
        let damaged = try EncryptedMediaReference(
            item: reference.item, byteSize: reference.byteSize, sha256: reference.sha256,
            encryptedDescriptor: changingBody(reference.encryptedDescriptor)
        )
        let substituted = EncryptedMedia.Upload(reference: damaged, data: photo.data)
        for key in [EncryptionIllustration.Key.matching, .different] {
            #expect(throws: ContentProtectionError.invalidSignature) {
                try example.open(.init(note: changingBody(packet.note), photo: photo), using: key)
            }
            #expect(throws: ContentProtectionError.invalidSignature) {
                try example.open(.init(note: packet.note, photo: substituted), using: key)
            }
        }
    }

    @Test func leavingLocksBothKeysEvenForACopyOfTheExample() throws {
        let example = try EncryptionIllustration.bundled(locale: .current)
        let previous = example
        example.clear()
        for key in [EncryptionIllustration.Key.matching, .different] {
            #expect(throws: ContentProtectionError.locked) {
                try previous.open(previous.packet, using: key)
            }
        }
    }

    private func changingBody(_ wire: String) throws -> String {
        let body = try ContentCipher(wire).payload
        var changed = body
        changed[changed.startIndex] ^= 1
        return wire.replacingOccurrences(of: body.base64EncodedString(), with: changed.base64EncodedString())
    }
}
