import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct EncryptionRotationOfferTests {
    @Test func laterSurvivesALostReplyAndPairVerification() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        var interrupted = pair.alice
        interrupted.losesReplacementReply = true
        await #expect(throws: URLError.self) { try await interrupted.resolve(.rotate) }

        let resumed = try await pair.alice.resolve()
        guard case .awaitingConfirmation = resumed.state.phase else { throw RestoreError.unexpected }
        #expect(resumed.state.automaticCheck == .continuity)
        let current = try #require(resumed.session)
        let device = try #require(resumed.state.cloudRecoveryOffer)
        #expect(device == current.identity.deviceID)
        let vault = EncryptionVault(user: pair.alice.user, storage: pair.alice.storage)
        let secret = try #require(try vault.secret(for: current.archiveID, synchronized: false))
        let shared = try vault.storage.names(synchronized: true)
        try vault.deferCloudRecovery(for: device)
        #expect(try Set(vault.storage.names(synchronized: true)) == Set(shared))
        #expect(try await pair.alice.resolve().state.cloudRecoveryOffer == nil)

        let verified = try await pair.confirmRotation(by: pair.alice).alice
        #expect(verified.identity.deviceID == device)
        #expect(try await pair.alice.resolve().state.rotationRecovery == .later(device))
        #expect(try vault.secret(for: current.archiveID, synchronized: true) == nil)
        let saved = try await pair.alice.resolve(.enableCloudRecovery(device: device))
        #expect(saved.state.cloudRecoveryEnabled)
        #expect(saved.state.rotationRecovery == nil)
        #expect(try vault.secret(for: current.archiveID, synchronized: true) == secret)
    }

    @Test(arguments: [true, false])
    func interruptedSaveBeforePairVerification(wroteSecret: Bool) async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let rotated = try await pair.alice.resolve(.rotate)
        guard case .awaitingConfirmation = rotated.state.phase else { throw RestoreError.unexpected }
        #expect(rotated.state.automaticCheck == .continuity)
        let current = try #require(rotated.session)
        let device = try #require(rotated.state.cloudRecoveryOffer)
        #expect(device == current.identity.deviceID)
        let storage = InterruptedCloudSave(base: pair.alice.storage, wroteSecret: wroteSecret)
        let interrupted = EncryptionCoordinator(
            vault: EncryptionVault(user: pair.alice.user, storage: storage), remote: pair.alice
        )
        let save = EncryptionAction.enableCloudRecovery(device: device)
        let failure = await #expect(throws: EncryptionCoordinator.CloudWriteFailure.self) {
            try await interrupted.resolve(save)
        }
        #expect(failure?.cause as? ContentProtectionError == .locked)

        let vault = EncryptionVault(user: pair.alice.user, storage: pair.alice.storage)
        let secret = try #require(try vault.secret(for: current.archiveID, synchronized: false))
        let resumed = try await pair.alice.resolve()
        #expect(resumed.state.phase == rotated.state.phase)
        #expect(resumed.state.automaticCheck == .continuity)
        #expect(resumed.state.cloudRecoveryOffer == (wroteSecret ? nil : device))
        #expect(resumed.state.cloudRecoveryEnabled == wroteSecret)
        #expect(try vault.secret(for: current.archiveID, synchronized: true) == (wroteSecret ? secret : nil))
        if !wroteSecret {
            let saved = try await pair.alice.resolve(save)
            #expect(saved.state.phase == rotated.state.phase)
            #expect(saved.state.cloudRecoveryOffer == nil)
            #expect(try vault.secret(for: current.archiveID, synchronized: true) == secret)
        }
    }

    @Test func onlyTheLatestRotationCanBeSavedOrDeferred() async throws {
        let server = RestoreDirectory()
        await server.rewind(RestoreSnapshot(couple: nil))
        let original = RestorePhone(user: UUID(), peer: UUID(), server: server)
        _ = try await original.resolve(.create)
        let phone = RestorePhone(user: original.user, peer: original.peer, server: server)
        let vault = EncryptionVault(user: phone.user, storage: phone.storage)
        let reset = try await phone.resolve(.startOver)
        #expect(!reset.state.cloudRecoveryEnabled)
        #expect(reset.state.cloudRecoveryOffer == nil)

        // The earlier key arrives late. Combining it rotates the current key.
        for name in try original.storage.names(synchronized: true) {
            let data = try #require(try original.storage.read(name, synchronized: true))
            try vault.put(data, at: name, sync: true)
        }
        let earlier = try #require(try await phone.resolve().state.earlierKey)
        let combined = try await phone.resolve(.recoverEarlier(earlier))
        let first = try #require(combined.state.cloudRecoveryOffer)
        let next = try await phone.resolve(.rotate)
        let current = try #require(next.session)
        #expect(next.state.phase == .ready)
        #expect(current.identity.deviceID != first)
        try vault.deferCloudRecovery(for: first)
        await #expect(throws: ContentProtectionError.staleRevision) {
            try await phone.resolve(.enableCloudRecovery(device: first))
        }
        #expect(try await phone.resolve().state.cloudRecoveryOffer == current.identity.deviceID)
        #expect(try vault.secret(for: current.archiveID, synchronized: true) == nil)
    }

    @Test func fullListRenewalKeepsItsOfferThroughReceiptRepair() async throws {
        let pair = try await RestorePair()
        let old = try await pair.confirm().alice
        let owner = await pair.alice.directory().account
        let original = EncryptionVault(user: owner.userID, storage: pair.alice.storage)
        let secret = try #require(try original.secret(for: old.archiveID, synchronized: true))
        let account = try #require(try owner.current())
        let archive = try PersonalArchive.recover(account, userID: owner.userID, secret: secret)
        let more = try (owner.devices.count..<32).map { _ in try archive.certify(InstallationKeys()) }
        var full = await pair.server.state
        full.people[owner.userID] = EncryptionPerson(
            userID: owner.userID, accounts: owner.accounts, devices: owner.devices + more,
            installation: owner.installation
        )
        await pair.server.rewind(full)
        let phone = RestorePhone(user: owner.userID, peer: pair.bob.user, server: pair.server)
        let vault = EncryptionVault(user: phone.user, storage: phone.storage)
        try vault.save(secret, for: old.archiveID, synchronized: true)
        let starting = try await phone.resolve()
        #expect(starting.state.phase == .renewDevices(archive: old.archiveID))
        #expect(starting.state.cloudRecoveryOffer == nil)
        let renewed = try await phone.resolve(.renewDevices(archive: old.archiveID))
        let current = try #require(renewed.session)
        #expect(renewed.state.cloudRecoveryOffer == current.identity.deviceID)
        #expect(try await pair.alice.resolve().state.cloudRecoveryOffer == nil)

        await pair.server.rewind(full)
        let waiting = try await phone.resolve()
        guard case .repair(let offer) = waiting.state.phase else { throw RestoreError.unexpected }
        #expect(waiting.state.cloudRecoveryOffer == nil)
        let repaired = try await phone.resolve(.repair(offer))
        #expect(repaired.session?.identity == current.identity)
        #expect(repaired.state.cloudRecoveryOffer == current.identity.deviceID)
        #expect(try vault.secret(for: current.archiveID, synchronized: true) == nil)
    }

    @Test func approvalDoesNotTransferTheInstallersOffer() async throws {
        let pair = try await RestorePair()
        let board = ApprovalBoard(server: pair.server)
        let owner = ApprovingPhone(phone: pair.alice, board: board)
        let current = try #require(try await owner.resolve(.rotate).session)
        let phone = RestorePhone(user: pair.alice.user, peer: pair.bob.user, server: pair.server)
        let requester = ApprovingPhone(phone: phone, board: board).coordinator()
        let request = try await requester.resolve(.request(.personal))
        guard case .request(let code, _, _) = request.state.phase else { throw RestoreError.unexpected }
        let pending = try #require(try await owner.resolve().state.requests.first)
        _ = try await owner.resolve(.approve(request: pending.id, code: code))
        let approved = try await requester.resolve()
        let second = try #require(approved.session)
        #expect(second.archiveKey == current.archiveKey)
        #expect(second.identity.deviceID != current.identity.deviceID)
        #expect(!approved.state.cloudRecoveryEnabled)
        #expect(approved.state.cloudRecoveryOffer == nil)
        #expect(try await owner.resolve().state.cloudRecoveryOffer == current.identity.deviceID)
    }
}

/// Keychain can reject the write or accept it and fail the read that confirms it.
private nonisolated struct InterruptedCloudSave: EncryptionStorage {
    let base: LifecycleStore
    let wroteSecret: Bool

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        if synchronized, name.hasPrefix("secret."), !wroteSecret { throw ContentProtectionError.locked }
        try base.insert(value, name: name, synchronized: synchronized)
    }

    func read(_ name: String, synchronized: Bool) throws -> Data? {
        let data = try base.read(name, synchronized: synchronized)
        if synchronized, name.hasPrefix("secret."), wroteSecret, data != nil { throw ContentProtectionError.locked }
        return data
    }

    func names(synchronized: Bool) throws -> [String] {
        try base.names(synchronized: synchronized)
    }
}
