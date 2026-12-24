import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct EncryptionCloudRecoveryTests {
    @Test func approvalAndRepairKeepTheRotatedKeyLocalUntilTheApprovedPhoneSavesIt() async throws {
        let pair = try await RestorePair()
        let old = try await pair.confirm().alice
        let beforeEnrollment = await pair.server.state
        let lost = ApprovingPhone(phone: pair.alice, board: ApprovalBoard(server: pair.server))
        let trusted = try cloudCopy(of: lost)
        let current = try await rotate(trusted, with: pair.bob)
        try #require(current.archiveID != old.archiveID && current.identity.epochID != old.identity.epochID)
        let secret = try #require(try trusted.vault.secret(for: current.archiveID, synchronized: false))

        let keys = PaeoniaEncryption.inMemory()
        let note = ContentBinding("note", object: UUID().encryptionID, revision: UUID().encryptionID)
        keys.install(try await pair.bob.ready())
        let message = try keys.sealText("after rotation", for: note)
        keys.install(old)
        #expect(throws: ContentProtectionError.missingKey) { try keys.openText(message, for: note) }
        #expect(try await lost.resolve().session == nil)

        let approved = try cloudCopy(of: trusted)
        let enrolled = try await approve(approved, from: trusted)
        #expect(enrolled.identity.deviceID != current.identity.deviceID)
        #expect(try trusted.vault.secret(for: current.archiveID, synchronized: true) == nil)
        #expect(try approved.vault.secret(for: current.archiveID, synchronized: false) == secret)
        #expect(try approved.vault.secret(for: current.archiveID, synchronized: true) == nil)
        keys.install(enrolled)
        #expect(try keys.openText(message, for: note) == "after rotation")

        try await repair(approved, from: beforeEnrollment, expecting: enrolled)
        let fresh = try cloudCopy(of: approved)
        let locked = try await fresh.resolve()
        #expect(locked.state.phase == .recovery(partnerAvailable: true))
        #expect(locked.session == nil)

        let saved = try await approved.resolve(.enableCloudRecovery(device: enrolled.identity.deviceID))
        #expect(saved.state.cloudRecoveryEnabled)
        #expect(try approved.vault.secret(for: current.archiveID, synchronized: true) == secret)
        try synchronize(from: approved, to: fresh)
        let unlocked = try await fresh.resolve()
        #expect(unlocked.state.phase == .ready)
        let recovered = try #require(unlocked.session)
        #expect(recovered.identity.deviceID != enrolled.identity.deviceID)
        #expect(recovered.archiveKey == current.archiveKey)
        keys.install(recovered)
        #expect(try keys.openText(message, for: note) == "after rotation")
    }

    @Test func consentForThePreviousDeviceCannotSaveTheReplacementKey() async throws {
        let pair = try await RestorePair()
        let previous = try await pair.confirm().alice
        let consent = EncryptionAction.enableCloudRecovery(device: previous.identity.deviceID)
        let next = try #require(try await pair.alice.resolve(.rotate).session)
        #expect(previous.identity.deviceID != next.identity.deviceID)
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await pair.alice.resolve(consent)
        }
        let vault = EncryptionVault(user: pair.alice.user, storage: pair.alice.storage)
        #expect(try vault.secret(for: next.archiveID, synchronized: true) == nil)
        #expect(try await pair.alice.resolve().state.cloudRecoveryEnabled == false)
    }

    private func cloudCopy(of source: ApprovingPhone) throws -> ApprovingPhone {
        let phone = source.phone
        let fresh = RestorePhone(user: phone.user, peer: phone.peer, server: phone.server)
        let copy = ApprovingPhone(phone: fresh, board: source.board)
        try synchronize(from: source, to: copy)
        return copy
    }

    private func synchronize(from source: ApprovingPhone, to destination: ApprovingPhone) throws {
        let storage = source.phone.storage
        for name in try storage.names(synchronized: true) {
            let data = try #require(try storage.read(name, synchronized: true))
            try destination.vault.put(data, at: name, sync: true)
        }
    }

    private func rotate(_ trusted: ApprovingPhone, with partner: RestorePhone) async throws -> EncryptionSession {
        try #require(try await trusted.resolve().state.phase == .ready)
        guard case .verify(let mine) = try await trusted.resolve(.rotate).state.phase,
              case .verify(let theirs) = try await partner.resolve().state.phase,
              case .awaitingConfirmation = try await trusted.resolve(.verify(code: theirs)).state.phase else {
            throw RestoreError.unexpected
        }
        _ = try await partner.resolve(.verify(code: mine))
        return try await trusted.phone.ready()
    }

    private func approve(_ next: ApprovingPhone, from trusted: ApprovingPhone) async throws -> EncryptionSession {
        let client = next.coordinator()
        try #require(try await client.resolve().session == nil)
        guard case .request(let code, _, .personal) = try await client.resolve(.request(.personal)).state.phase else {
            throw RestoreError.unexpected
        }
        let request = try #require(try await trusted.resolve().state.requests.first { $0.scope == .personal })
        _ = try await trusted.resolve(.approve(request: request.id, code: code))
        let unlocked = try await client.resolve()
        #expect(unlocked.state.phase == .ready)
        #expect(!unlocked.state.cloudRecoveryEnabled)
        return try #require(unlocked.session)
    }

    private func repair(
        _ approved: ApprovingPhone, from snapshot: RestoreSnapshot, expecting enrolled: EncryptionSession
    ) async throws {
        // The rotation signer was not yet enrolled in this snapshot.
        await approved.phone.server.rewind(snapshot)
        guard case .repair(let offer) = try await approved.resolve().state.phase else { throw RestoreError.unexpected }
        let repaired = try await approved.resolve(.repair(offer))
        #expect(repaired.state.phase == .ready)
        #expect(repaired.session?.identity == enrolled.identity)
        #expect(!repaired.state.cloudRecoveryEnabled)
        #expect(try approved.vault.secret(for: enrolled.archiveID, synchronized: true) == nil)
    }
}
