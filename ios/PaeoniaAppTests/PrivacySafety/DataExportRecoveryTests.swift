import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportRecoveryTests {
    /// This installation received released history from the same verified couple.
    /// It lacks the original archive and does not possess an old relationship root.
    private func grant(_ fixture: DataExportFixture, item: String? = nil) throws -> EncryptionSession {
        let old = fixture.pair.session(for: fixture.pair.alice)
        let newID = UUID()
        let newKey = SymmetricKey(size: .bits256)
        var keys = EncryptionSession(
            identity: old.identity, archiveID: newID, archiveKey: newKey, signingKey: old.signingKey,
            archives: [newID: newKey], epochs: [:], signers: old.signers,
            released: [fixture.pair.epoch: try old.sharedKey(for: fixture.pair.epoch)]
        )
        if let item {
            let header = try fixture.encryption.inspect(item)
            keys.releasedItems[header.encoded.transcriptHash] = try old.wrappingKey(for: header)
        }
        return keys
    }

    @Test func existingCoupleCanRecoverAnAlreadySharedAuthoredNote() async throws {
        let fixture = DataExportFixture()
        let bytes = try fixture.part([fixture.note()])
        fixture.encryption.install(try grant(fixture))
        let receipt = try await fixture.download(bytes)
        let zip = try Data(contentsOf: #require(receipt.files.first))
        #expect(receipt.unavailable == 0)
        #expect(zip.contains(Data(fixture.marker.utf8)))
    }

    @Test(arguments: [false, true])
    func releasedNoteKeyDoesNotReleaseEveryLetter(individualGrant: Bool) async throws {
        let fixture = DataExportFixture()
        let id = UUID().encryptionID
        let binding = ContentBinding(
            "letter_body", object: id, revision: fixture.revision.encryptionID, audience: .gated
        )
        let wire = try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: binding)
        let row: DataExportFixture.Row = [
            "id": id, "couple_id": fixture.pair.couple.encryptionID,
            "author_user_id": fixture.userID, "body": wire, "content_revision": fixture.revision.encryptionID
        ]
        let bytes = try fixture.part([row], table: "letters")
        fixture.encryption.install(try grant(fixture, item: individualGrant ? wire : nil))
        let receipt = try await fixture.download(bytes)
        let zip = try Data(contentsOf: #require(receipt.files.first))
        #expect(receipt.unavailable == (individualGrant ? 0 : 1))
        #expect(receipt.needsRecovery == !individualGrant)
        #expect(zip.contains(Data(fixture.marker.utf8)) == individualGrant)
    }

    @Test func letterWithSignedButUnauthenticBodyStillChecksTheTemplate() async throws {
        let fixture = DataExportFixture()
        let id = UUID().encryptionID
        let revision = fixture.revision.encryptionID
        let body = ContentBinding("letter_body", object: id, revision: revision, audience: .gated)
        let wire = try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: body)
        var parts = wire.components(separatedBy: ".")
        try #require(parts.count == 14)
        var payload = try #require(Data(base64Encoded: parts[12]))
        payload[payload.count - 1] ^= 1
        parts[12] = payload.base64EncodedString()
        let signed = Data(parts.dropLast().joined(separator: ".").utf8)
        parts[13] = try fixture.pair.alice.signing.signature(for: signed).rawRepresentation.base64EncodedString()
        let template = ContentBinding("letter_template", object: id, revision: revision, audience: .gated)
        var row: DataExportFixture.Row = [
            "id": id, "couple_id": fixture.pair.couple.encryptionID, "author_user_id": fixture.userID,
            "body": parts.joined(separator: "."), "content_revision": revision,
            "sealed_template": try fixture.encryption.sealEphemeral(Data("miss_you ".utf8), for: template)
        ]
        let part = try fixture.part([row], table: "letters")
        let receipt = try await fixture.download(part)
        let zip = try Data(contentsOf: #require(receipt.files.first))
        #expect(receipt.unavailable == 1)
        #expect(!receipt.needsRecovery)
        #expect(zip.contains(Data("miss_you".utf8)))
        #expect(zip.contains(Data("verification_failed".utf8)))
        #expect(!zip.contains(Data(fixture.marker.utf8)))
        #expect(!zip.contains(Data("p1.".utf8)))
        row["sealed_template"] = wire
        let wrongKind = try fixture.part([row], table: "letters")
        await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(wrongKind) }
    }

    @Test func releasedBodyOfImportedLetterDoesNotRecoverItsTemplate() async throws {
        let fixture = DataExportFixture()
        let id = UUID().encryptionID
        let revision = fixture.revision.encryptionID
        func imported(_ kind: String, _ value: String) throws -> String {
            let field = ContentBinding(kind, object: id, revision: revision, audience: .gated)
            return try fixture.encryption.sealImported(Data(value.utf8), for: field)
        }
        let body = try imported("letter_body", fixture.marker)
        let template = try imported("letter_template", "miss_you        ")
        let row: DataExportFixture.Row = [
            "id": id, "couple_id": fixture.pair.couple.encryptionID, "author_user_id": fixture.userID,
            "body": body, "sealed_template": template, "content_revision": revision
        ]
        let bytes = try fixture.part([row], table: "letters")
        fixture.encryption.install(try grant(fixture, item: body))
        let receipt = try await fixture.download(bytes)
        let zip = try Data(contentsOf: #require(receipt.files.first))
        #expect(receipt.unavailable == 1)
        #expect(receipt.needsRecovery)
        #expect(zip.contains(Data(fixture.marker.utf8)))
        #expect(zip.contains(Data("unavailable.json".utf8)))
        #expect(zip.contains(Data("missing_key".utf8)))
        #expect(zip.contains(Data("template_key".utf8)))
        #expect(!zip.contains(Data("miss_you".utf8)))
        #expect(!zip.contains(Data("p1.ig.".utf8)))
        #expect(!zip.contains(Data(revision.utf8)))
    }

    @Test func personalFieldsStayMissingWithOnlyReleasedRelationshipHistory() async throws {
        let fixture = DataExportFixture()
        let binding = ContentBinding(
            "profile_name", object: fixture.userID, revision: fixture.revision.encryptionID, audience: .personal
        )
        let wire = try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: binding)
        let row: DataExportFixture.Row = [
            "user_id": fixture.userID, "display_name": wire, "name_revision": fixture.revision.encryptionID
        ]
        let bytes = try fixture.part([row], table: "profiles")
        fixture.encryption.install(try grant(fixture))
        let receipt = try await fixture.download(bytes)
        let zip = try Data(contentsOf: #require(receipt.files.first))
        #expect(receipt.unavailable == 1)
        #expect(receipt.needsRecovery)
        #expect(!zip.contains(Data(fixture.marker.utf8)))
    }
}
