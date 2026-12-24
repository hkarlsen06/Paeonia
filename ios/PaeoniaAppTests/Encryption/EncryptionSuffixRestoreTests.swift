import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionSuffixRestoreTests {
    @Test func signedInstallationIDsKeepTheOriginalReceiptEncoding() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        _ = try await pair.alice.resolve(.rotate)
        let owner = await pair.alice.directory().account
        let head = try #require(try owner.current())
        let vault = EncryptionVault(user: pair.alice.user, storage: pair.alice.storage)
        let signed = try #require(try vault.receipt(head.transcript.transcriptHash))
        let previous = try #require(signed.evidence.previousDeviceID)
        let local = try JSONEncoder().encode(signed.evidence)
        let raw = try #require(try JSONSerialization.jsonObject(with: local) as? [String: String])
        #expect(raw["device_id"] == signed.device.id.uuidString)
        #expect(raw["previous_device_id"] == previous.uuidString)
        let secret = try #require(try vault.secret(for: head.archiveID, synchronized: false))
        let archive = try PersonalArchive.recover(head, userID: pair.alice.user, secret: secret)
        let repair = try VaultRestoration(records: [signed], archive: archive)
        let wire = try JSONEncoder().encode(repair)
        let object = try #require(try JSONSerialization.jsonObject(with: wire) as? [String: Any])
        let records = try #require(object["records"] as? [[String: Any]])
        let fields = try #require(records.first?["evidence"] as? [String: String])
        #expect(fields["device_id"] == signed.device.id.encryptionID)
        #expect(fields["previous_device_id"] == previous.encryptionID)
        try vault.remember(signed, synchronize: true)
    }

    @Test func aHistoricalAcceptanceUsesTheSignedIdentifierOnTheWire() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let accepted = try #require(await pair.server.state.epochs.first)
        let repair = try EpochRestoration(accepted, installation: InstallationKeys(), history: [accepted])
        let data = try JSONEncoder().encode(repair)
        let fields = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let rows = try #require(fields["history"] as? [[String: Any]])
        let device = try #require(accepted.acceptedBy)
        #expect(rows.first?["accepted_by"] as? String == device.encryptionID)
        #expect(fields["accepted_by"] as? String == device.encryptionID)
        #expect((fields["epoch"] as? [String: Any])?["accepted_by"] == nil)
    }

    @Test func aResetPhoneCanRecoverItsNewHeadAfterARewind() async throws {
        let pair = try await RestorePair()
        let original = try await pair.confirm()
        let before = await pair.server.state
        let reset = RestorePhone(user: pair.alice.user, peer: pair.bob.user, server: pair.server)
        let fresh = try #require(try await reset.resolve(.startOver).session)
        await pair.server.rewind(before)
        let offer = try await reset.resolve()
        #expect(offer.session == nil)
        #expect(await pair.server.attempts.isEmpty)
        #expect(fresh.archives[original.alice.archiveID] == nil)
        guard case .repair(let request) = offer.state.phase else {
            Issue.record("No restore offer")
            return
        }
        let repaired = try #require(try await reset.resolve(.repair(request)).session)
        #expect(repaired.archiveID == fresh.archiveID)
        #expect(repaired.archiveKey == fresh.archiveKey)
        #expect(repaired.archives[original.alice.archiveID] == nil)
        #expect(await pair.server.attempts == [.restoreArchives])
    }

    @Test func twoRotationsReappearWithoutReactivatingTheIntermediateDevice() async throws {
        let pair = try await RestorePair()
        let original = try await pair.confirm()
        let before = await pair.server.state
        _ = try await pair.alice.resolve(.rotate)
        _ = try await pair.confirmRotation(by: pair.alice)
        _ = try await pair.alice.resolve(.rotate)
        let latest = try await pair.confirmRotation(by: pair.alice)
        #expect(latest.alice.archives[original.alice.archiveID] != nil)
        await pair.server.rewind(before)
        let offer = try await pair.alice.resolve()
        #expect(offer.session == nil)
        #expect(await pair.server.attempts.isEmpty)
        guard case .repair(let request) = offer.state.phase else {
            Issue.record("No restore offer")
            return
        }
        let stale = EncryptionAccessState.Repair(previous: "-", latest: request.latest)
        await #expect(throws: ContentProtectionError.staleRevision) { try await pair.alice.resolve(.repair(stale)) }
        #expect(await pair.server.attempts.isEmpty)
        let repaired = try #require(try await pair.alice.resolve(.repair(request)).session)
        #expect(repaired.identity == latest.alice.identity)
        #expect(repaired.archives == latest.alice.archives)
        #expect(repaired.epochs == latest.alice.epochs)
        #expect(await pair.server.attempts == [.restoreArchives, .restore])
        #expect(try await pair.bob.ready().identity == latest.bob.identity)
        let stored = await pair.server.state
        #expect(stored.people[pair.alice.user]?.devices.filter { $0.revokedAt == nil }.count == 1)
        #expect(stored.epochs.filter { $0.endedAt == nil }.count == 1)
    }
}
