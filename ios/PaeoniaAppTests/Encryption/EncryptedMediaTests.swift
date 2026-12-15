import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import PaeoniaApp

struct EncryptedMediaTests {
    @Test func onlyTheIntendedPartnerCanReadTheOriginalPhoto() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let stranger = try EncryptionFixture.makePair().alice
        let original = try Self.photo()
        let item = try Self.story(alice)
        let upload = try EncryptedMedia.seal(original, metadata: Self.jpeg, item: item, audience: .shared,
                                             encryption: alice)
        let wire = try JSONEncoder().encode(upload.reference)
        #expect(!upload.data.contains(original))
        #expect(!wire.contains(Data("image/jpeg".utf8)))
        #expect(!wire.contains(Data(SHA256.hash(data: original).paeoniaHexString.utf8)))
        let row = try JSONDecoder().decode(EncryptedMediaReference.self, from: wire)
        let restored = try EncryptedMedia.open(upload.data, reference: row, encryption: bob)
        #expect(restored == original)
        #expect(throws: (any Error).self) {
            try EncryptedMedia.open(upload.data, reference: row, encryption: stranger)
        }
        let repeated = try EncryptedMedia.seal(original, metadata: Self.jpeg, item: Self.story(alice),
                                               audience: .shared, encryption: alice)
        #expect(repeated.data != upload.data)
        #expect(throws: (any Error).self) {
            try EncryptedMedia.open(repeated.data, reference: row, encryption: bob)
        }
    }

    @Test func rejectsEverySubstitutedFieldAndDamagedBytes() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let upload = try EncryptedMedia.seal(Self.photo(), metadata: Self.jpeg, item: Self.story(alice),
                                             audience: .shared, encryption: alice)
        let reference = upload.reference
        let data = try JSONEncoder().encode(reference)
        let original = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let substitutions: [String: Any] = [
            "id": UUID().uuidString, "owner_user_id": UUID().uuidString, "reserved_parent_id": UUID().uuidString,
            "reserved_by_client_operation_id": UUID().uuidString, "upload_purpose": "memory_photo",
            "media_type": "video", "byte_size": upload.data.count + 1, "sha256": String(repeating: "0", count: 64),
            "encrypted_descriptor": reference.encryptedDescriptor + "x"
        ]
        for (field, replacement) in substitutions {
            var changed = original
            changed[field] = replacement
            let row = try JSONDecoder().decode(
                EncryptedMediaReference.self, from: JSONSerialization.data(withJSONObject: changed)
            )
            #expect(throws: (any Error).self, "substituted \(field)") {
                try EncryptedMedia.open(upload.data, reference: row, encryption: bob)
            }
        }
        var corrupted = upload.data
        corrupted[corrupted.count - 1] ^= 1
        for damage in [corrupted, upload.data.dropLast(), upload.data + Data([0])] {
            #expect(throws: (any Error).self) {
                try EncryptedMedia.open(damage, reference: reference, encryption: bob)
            }
        }
    }

    @Test func authorCanExportMetadataAndFileWithoutRevealingTheKey() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let item = try Self.story(alice)
        let original = try Self.photo()
        let upload = try EncryptedMedia.seal(original, metadata: Self.jpeg, item: item,
                                             audience: .shared, encryption: alice)
        #expect(try EncryptedMedia.metadataForExport(
            reference: upload.reference, requester: item.ownerUserID, encryption: alice
        ) == Self.jpeg)
        #expect(throws: (any Error).self) {
            try EncryptedMedia.openForExport(upload.data, reference: upload.reference,
                                             requester: item.ownerUserID, encryption: bob)
        }
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = directory.appending(path: "source")
        let output = directory.appending(path: "readable.jpg")
        try upload.data.dropLast().write(to: source)
        #expect(throws: (any Error).self) {
            try EncryptedMedia.openForExport(source, to: output, reference: upload.reference,
                                             requester: item.ownerUserID, encryption: alice)
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        try upload.data.write(to: source)
        let metadata = try EncryptedMedia.openForExport(source, to: output, reference: upload.reference,
                                                       requester: item.ownerUserID, encryption: alice)
        #expect(metadata == Self.jpeg)
        #expect(try Data(contentsOf: output) == original)
    }

    static func story(_ encryption: PaeoniaEncryption) throws -> MediaFileIdentity {
        MediaFileIdentity(
            id: UUID(), ownerUserID: try encryption.requireIdentity().userID,
            parentID: UUID(), reserveOperationID: UUID(), purpose: "story_photo", mediaType: "image"
        )
    }

    static let jpeg = EncryptedMediaMetadata(mimeType: "image/jpeg", fileExtension: "jpg", width: 20, height: 10)

    static func photo() throws -> Data {
        let context = try #require(CGContext(
            data: nil, width: 20, height: 10, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(red: 0.2, green: 0.3, blue: 0.7, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 20, height: 10))
        let image = try #require(context.makeImage())
        let output = NSMutableData()
        let target = try #require(CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(target, image, nil)
        try #require(CGImageDestinationFinalize(target))
        return output as Data
    }
}
