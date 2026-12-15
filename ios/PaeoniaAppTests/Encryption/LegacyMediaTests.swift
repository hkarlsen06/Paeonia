import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

struct LegacyMediaTests {
    private static let description = "Before encryption, an evening sky ☁️"
    private static let grant = "https://storage.example.test/secret-upload-grant"

    private func ticket(
        _ owner: PaeoniaEncryption, _ bytes: Data, changes: [String: Any] = [:]
    ) throws -> LegacyMediaTicket {
        let author = try owner.requireIdentity().userID
        var fields: [String: Any] = [
            "id": UUID().uuidString, "owner_user_id": author.uuidString,
            "reserved_parent_id": UUID().uuidString, "reserved_by_client_operation_id": UUID().uuidString,
            "reserved_parent_kind": "story", "upload_purpose": "story_photo", "media_type": "image",
            "personal": false, "share_profile": false, "width": 20, "height": 10,
            "sha256": SHA256.hash(data: bytes).paeoniaHexString, "byte_size": bytes.count,
            "mime_type": "image/jpeg", "file_extension": "jpg", "accessibility_text": Self.description
        ]
        fields.merge(changes) { _, changed in changed }
        let object: [String: Any] = [
            "ticket": UUID().uuidString, "version": String(repeating: "a", count: 64),
            "source": fields, "upload_url": Self.grant
        ]
        return try JSONDecoder().decode(LegacyMediaTicket.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func originalAndReplacementAreComparedAfterColdResume() async throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let bytes = try EncryptedMediaTests.photo()
        let message = try ticket(alice, bytes)
        let source = message.source
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "original.jpg")
        try bytes.write(to: file)
        try await message.checkOriginal(file)
        let cache = folder.appending(path: "persistent")
        let storage = LegacyMediaStaging(directory: cache)
        let first = try await storage.prepare(message, original: file, encryption: alice)
        let encrypted = try Data(contentsOf: first.file)
        #expect(!encrypted.contains(bytes))
        #expect(try alice.inspect(first.replacement.encryptedDescriptor).imported)
        let alt = try #require(first.replacement.accessibilityText)
        #expect(try bob.openText(
            alt, for: source.descriptionBinding(ticket: message.ticket), author: source.item.ownerUserID
        ) == Self.description)
        let receipt = try Data(contentsOf: first.file.deletingLastPathComponent().appending(path: "receipt"))
        for marker in [source.sha256, Self.description, Self.grant, "image/jpeg"] {
            #expect(!receipt.contains(Data(marker.utf8)))
        }
        try await storage.remember("stored-fixture", for: message.ticket)
        let cold = LegacyMediaStaging(directory: cache)
        let second = try await cold.prepare(message, original: file, encryption: alice)
        #expect(second.replacement == first.replacement)
        #expect(try Data(contentsOf: second.file) == encrypted)
        #expect(second.storageID == "stored-fixture")
        let received = folder.appending(path: "download.bin")
        try encrypted.write(to: received)
        try await message.checkDownload(received, against: file, value: second.replacement, encryption: alice)
        let reference = second.replacement.reference(item: source.item)
        #expect(try EncryptedMedia.open(encrypted, reference: reference, encryption: bob) == bytes)
        #expect(try EncryptedMedia.metadataForExport(
            reference: reference, requester: source.item.ownerUserID, encryption: alice
        ) == EncryptedMediaTests.jpeg)
        #expect(throws: (any Error).self) { try message.verify(second.replacement, encryption: bob) }
        await cold.remove(message.ticket)
        #expect(!FileManager.default.fileExists(atPath: first.file.path))
    }

    @Test func corruptionOfSourceStagedFileOrReadbackNeverVerifies() async throws {
        let alice = try EncryptionFixture.makePair().alice
        let bytes = try EncryptedMediaTests.photo()
        let message = try ticket(alice, bytes)
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "source.jpg")
        try bytes.write(to: file)
        let cache = LegacyMediaStaging(directory: folder.appending(path: "cache"))
        let first = try await cache.prepare(message, original: file, encryption: alice)
        let changed = Data([bytes[0] ^ 1]) + bytes.dropFirst()
        try changed.write(to: file)
        await #expect(throws: (any Error).self) { try await message.checkOriginal(file) }
        await #expect(throws: (any Error).self) {
            try await message.checkDownload(first.file, against: file, value: first.replacement, encryption: alice)
        }
        try bytes.write(to: file)
        var damaged = try Data(contentsOf: first.file)
        damaged[damaged.count - 1] ^= 1
        try damaged.write(to: first.file)
        await #expect(throws: (any Error).self) {
            try await message.checkDownload(first.file, against: file, value: first.replacement, encryption: alice)
        }
        await #expect(throws: (any Error).self) {
            try await cache.prepare(message, original: file, encryption: alice)
        }
        let files = try FileManager.default.contentsOfDirectory(atPath: folder.path)
        #expect(Set(files) == ["source.jpg", "cache"])
    }

    @Test func importRefusesRegularUploadAndIncorrectRoles() throws {
        let alice = try EncryptionFixture.makePair().alice
        let owner = try alice.requireIdentity()
        let bytes = try EncryptedMediaTests.photo()
        let message = try ticket(alice, bytes, changes: ["accessibility_text": NSNull()])
        let regular = try EncryptedMedia.seal(
            bytes, metadata: EncryptedMediaTests.jpeg, item: message.source.item, audience: .shared, encryption: alice
        )
        let replacement = LegacyMediaReplacement(
            byteSize: regular.reference.byteSize, sha256: regular.reference.sha256,
            encryptedDescriptor: regular.reference.encryptedDescriptor,
            sharedDescriptor: nil, accessibilityText: nil, sealedBounds: nil
        )
        #expect(throws: (any Error).self) { try message.verify(replacement, encryption: alice) }
        let invalid: [[String: Any]] = [
            ["reserved_parent_kind": "thread_message_media"], ["owner_user_id": UUID().uuidString],
            ["personal": true], ["share_profile": true], ["byte_size": 100_000_000], ["width": -2],
            ["sha256": "bad"], ["file_extension": "../x"], ["media_type": "voice"]
        ]
        for change in invalid {
            let other = try ticket(alice, bytes, changes: change)
            #expect(throws: (any Error).self) { try other.source.validate(owner: owner) }
        }
    }

    @Test func profileHasIndependentArchiveAndPartnerWrappers() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let owner = try alice.requireIdentity()
        let bytes = try EncryptedMediaTests.photo()
        let message = try ticket(alice, bytes, changes: [
            "reserved_parent_kind": "profile_photo", "reserved_parent_id": owner.userID.uuidString,
            "upload_purpose": "profile_photo", "personal": true, "share_profile": true, "accessibility_text": NSNull()
        ])
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "original.jpg")
        let sealed = folder.appending(path: "output.bin")
        try bytes.write(to: file)
        let value = try message.seal(file, to: sealed, encryption: alice)
        try message.verify(value, encryption: alice)
        let personal = value.reference(item: message.source.item)
        let grant = try #require(value.sharedDescriptor)
        let partner = EncryptedMediaReference(
            item: message.source.item, byteSize: value.byteSize, sha256: value.sha256, encryptedDescriptor: grant
        )
        let data = try Data(contentsOf: sealed)
        #expect(try EncryptedMedia.open(data, reference: personal, encryption: alice) == bytes)
        #expect(throws: (any Error).self) { try EncryptedMedia.open(data, reference: personal, encryption: bob) }
        #expect(try EncryptedMedia.open(data, reference: partner, encryption: bob) == bytes)
    }

    @Test func geometryAndDescriptionMoveInsideSeparateImportedEnvelopes() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let bytes = Data("geometry-only test fixture".utf8)
        let message = try ticket(alice, bytes, changes: [
            "reserved_parent_kind": "widget_drawing_revision", "upload_purpose": "widget_drawing_payload",
            "media_type": "drawing_payload", "mime_type": "application/octet-stream", "file_extension": "pkdrawing",
            "width": NSNull(), "height": NSNull(),
            "geometry": ["x": 40, "y": 72, "width": 17, "height": 48, "canvasSide": 360,
                         "strokeCount": 32, "pointCount": 450]
        ])
        let folder = try temporaryFolder()
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appending(path: "drawing")
        try bytes.write(to: file)
        let value = try message.seal(file, to: folder.appending(path: "sealed"), encryption: alice)
        try message.verify(value, encryption: alice)
        let sealed = try #require(value.sealedBounds)
        #expect(try alice.inspect(sealed).imported)
        let bounds = SealedWidgetBounds(sealed: sealed, accessibilityText: value.accessibilityText)
        let opened = try bounds.open(scope: message.source.boundsScope, encryption: bob)
        #expect(opened.geometry == message.source.geometry)
        #expect(opened.description == Self.description)
    }

    private func temporaryFolder() throws -> URL {
        let folder = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }
}
