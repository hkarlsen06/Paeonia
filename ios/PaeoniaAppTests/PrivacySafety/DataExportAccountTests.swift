import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportAccountTests {
    typealias Row = DataExportFixture.Row

    @Test func personalProfileUsesOwnerCopyOnly() throws {
        let fixture = DataExportFixture()
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        let revision = fixture.revision.encryptionID
        let personal = ContentBinding("profile_name", object: fixture.userID, revision: revision, audience: .personal)
        let shared = ContentBinding(
            "shared_profile_name", object: fixture.userID, revision: revision + ":" + fixture.pair.epoch.encryptionID
        )
        var row: Row = [
            "user_id": fixture.userID, "name_revision": revision,
            "display_name": try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: personal)
        ]
        let given = try reader.readable(row, table: "profiles") { _ in Issue.record("Missing name") }
        #expect(given["display_name"] as? String == fixture.marker)
        #expect(given["name_revision"] == nil)
        row["shared_display_name"] = try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: shared)
        #expect(throws: DataExportServiceError.integrity) { try reader.readable(row, table: "profiles") { _ in } }
        row["display_name"] = row.removeValue(forKey: "shared_display_name")
        #expect(throws: DataExportServiceError.integrity) { try reader.readable(row, table: "profiles") { _ in } }
    }

    @Test func nicknameBoundToThisRelationshipEvenWithAPersonalKey() throws {
        let fixture = DataExportFixture()
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        let nickname = ContentBinding(
            "partner_nickname", object: fixture.pair.couple.encryptionID,
            revision: fixture.revision.encryptionID, audience: .personal
        )
        var row: Row = [
            "couple_id": fixture.pair.couple.encryptionID, "user_id": fixture.userID,
            "nickname_revision": fixture.revision.encryptionID,
            "partner_nickname": try fixture.encryption.sealEphemeral(Data(fixture.marker.utf8), for: nickname)
        ]
        let given = try reader.readable(row, table: "couple_members") { _ in Issue.record("Missing nickname") }
        #expect(given["partner_nickname"] as? String == fixture.marker)
        row["couple_id"] = UUID().encryptionID
        #expect(throws: DataExportServiceError.integrity) { try reader.readable(row, table: "couple_members") { _ in } }
    }

    @Test func oldSignerAloneCannotRestoreALostArchive() async throws {
        let fixture = DataExportFixture()
        let part = try fixture.part([fixture.note()])
        let pair = fixture.pair
        let mutable = pair.session(for: pair.alice)
        let newID = UUID()
        let newKey = SymmetricKey(size: .bits256)
        let replacement = EncryptionSession(
            identity: mutable.identity, archiveID: newID, archiveKey: newKey, signingKey: mutable.signingKey,
            archives: [newID: newKey], epochs: [:], signers: mutable.signers
        )
        fixture.encryption.install(replacement)
        let receipt = try await fixture.download(part)
        #expect(receipt.needsRecovery)
        #expect(receipt.unavailable == 1)
        let bytes = try Data(contentsOf: #require(receipt.files.first))
        #expect(!bytes.contains(Data(fixture.marker.utf8)))
        #expect(bytes.contains(Data("unavailable.json".utf8)))
    }

    @Test func anInvalidBatteryCannotProvideFallbackPlaintext() throws {
        let fixture = DataExportFixture()
        let reader = try fixture.reader(workspace: DataExportWorkspace())
        let field = ContentBinding("member_battery", object: fixture.userID, revision: "1000:phone")
        let wire = try fixture.encryption.sealEphemeral(Data(#"{"level":42}"#.utf8), for: field)
        var battery: Row = [
            "device": "phone", "reported_at": "1970-01-01T00:00:01.000Z", "value": try fixture.badSignature(wire)
        ]
        var row: Row = [
            "couple_id": fixture.pair.couple.encryptionID, "user_id": fixture.userID, "sealed_battery": battery
        ]
        var gaps = [DataExportGap]()
        let output = try reader.readable(row, table: "member_status") { gaps.append($0) }
        #expect(gaps.map(\.field) == ["battery"])
        #expect(gaps.first?.reason == .verificationFailed)
        let metadata = try #require(output["battery"] as? Row)
        #expect(metadata["level"] == nil && metadata["value"] == nil)
        battery["level"] = 42
        row["sealed_battery"] = battery
        #expect(throws: DataExportServiceError.integrity) {
            try reader.readable(row, table: "member_status") { _ in }
        }
    }

    @Test func existingSigningKeyFromDifferentUserFailsInsteadOfReportingKeyLoss() async throws {
        let fixture = DataExportFixture()
        let part = try fixture.part([fixture.note()])
        let pair = fixture.pair
        let me = pair.alice
        let mixed = EncryptionSession(
            identity: pair.session(for: me).identity,
            archiveID: me.archive, archiveKey: me.key, signingKey: me.signing, archives: [me.archive: me.key],
            epochs: [pair.epoch: pair.shared], signers: [me.device: pair.bob.signer]
        )
        fixture.encryption.install(mixed)
        await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(part) }
    }
}
