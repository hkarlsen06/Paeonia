import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionCapacityTests {
    @Test func theLastSlotStillEnrollsAndTheNextPhoneNeedsExplicitRenewal() async throws {
        let pair = try await RestorePair()
        let first = try await pair.confirm().alice
        let newer = try #require(try await pair.alice.resolve(.rotate).session)
        _ = try await pair.alice.resolve(.enableCloudRecovery(device: newer.identity.deviceID))
        let current = try await pair.confirmRotation(by: pair.alice).alice
        try await pair.alice.fillDeviceList(to: 31)
        let last = try pair.alice.newPhone()
        let enrolled = try await last.resolve()
        try #require(enrolled.state.phase == .ready && enrolled.state.devices.count == 32)
        let active = try await last.phone.ready()
        #expect(active.archiveKey == current.archiveKey)

        let next = try pair.alice.newPhone()
        let signOuts = Mutex(0)
        let client = EncryptionCoordinator(vault: next.vault, remote: next) {
            signOuts.withLock { $0 += 1 }
        }
        let offer = try await client.resolve()
        try #require(offer.state.phase == .renewDevices(archive: current.archiveID))
        #expect(offer.session == nil)
        #expect(signOuts.withLock { $0 } == 0)
        #expect(await next.board.requests.isEmpty)
        #expect(await pair.server.attempts.isEmpty)

        let renewed = try await client.resolve(.renewDevices(archive: current.archiveID))
        #expect(signOuts.withLock { $0 } == 1)
        #expect(await pair.server.attempts == [.restoreArchives])
        #expect(renewed.state.automaticCheck == nil)
        #expect(!renewed.state.cloudRecoveryEnabled)
        let personal = try #require(renewed.session)
        #expect(personal.identity.epochID == nil)
        #expect(personal.archives[first.archiveID] == first.archiveKey)
        #expect(personal.archives[current.archiveID] == current.archiveKey)
        #expect(try next.vault.secret(for: personal.archiveID, synchronized: true) == nil)
        try await checkRotation(next, after: active, renewed: personal)
        #expect(try await last.resolve().session == nil)
        #expect(try await pair.alice.resolve().state.keyWasReplaced)
        try await checkPair(next.phone, with: pair.bob, before: current)
    }

    @Test func aLoginNeedsThePersonalTransferAndSignOutMustSucceedBeforeRenewal() async throws {
        let pair = try await RestorePair()
        let current = try await pair.confirm().alice
        try await pair.alice.fillDeviceList(to: 32)
        let next = try pair.alice.newPhone(cloud: false)
        let client = EncryptionCoordinator(vault: next.vault, remote: next) { throw RestoreError.unexpected }
        let renew = EncryptionAction.renewDevices(archive: current.archiveID)
        let login = try await client.resolve()
        #expect(login.state.phase == .recovery(partnerAvailable: true))
        #expect(login.session == nil)
        await #expect(throws: ContentProtectionError.self) { try await client.resolve(renew) }

        let owner = ApprovingPhone(phone: pair.alice, board: next.board)
        guard case .request(let code, _, .personal) = try await client.resolve(.request(.personal)).state.phase else {
            throw RestoreError.unexpected
        }
        let request = try #require(try await owner.resolve().state.requests.first)
        _ = try await owner.resolve(.approve(request: request.id, code: code))
        let offer = try await client.resolve()
        #expect(offer.state.phase == .renewDevices(archive: current.archiveID))
        #expect(offer.session == nil)
        await #expect(throws: RestoreError.self) { try await client.resolve(renew) }
        #expect(await pair.server.attempts.isEmpty)
        #expect(try await pair.alice.ready().archiveID == current.archiveID)

        let restarted = next.coordinator()
        #expect(try await restarted.resolve().state.phase == .renewDevices(archive: current.archiveID))
        let recovered = try #require(try await restarted.resolve(renew).session)
        #expect(recovered.archives[current.archiveID] == current.archiveKey)
        #expect(await pair.server.attempts == [.restoreArchives])
    }

    @Test func renewalRechecksTheArchiveAndDeviceListBeforeSigningAnyoneOut() async throws {
        let pair = try await RestorePair()
        let current = try await pair.confirm().alice
        try await pair.alice.fillDeviceList(to: 31)
        let before = await pair.server.state
        let last = try pair.alice.newPhone()
        _ = try await last.resolve()
        let next = try pair.alice.newPhone()
        let client = EncryptionCoordinator(vault: next.vault, remote: next) { throw RestoreError.unexpected }
        let renew = EncryptionAction.renewDevices(archive: current.archiveID)
        try #require(try await client.resolve().state.phase == .renewDevices(archive: current.archiveID))
        await #expect(throws: ContentProtectionError.self) { try await client.resolve(.renewDevices(archive: UUID())) }
        await #expect(throws: ContentProtectionError.self) { try await last.resolve(renew) }
        #expect(await pair.server.attempts.isEmpty)

        await pair.server.rewind(before)
        await #expect(throws: ContentProtectionError.self) { try await client.resolve(renew) }
        #expect(await pair.server.attempts.isEmpty)
        #expect(try await client.resolve().session?.archiveID == current.archiveID)
    }

    enum Damage: CaseIterable, Sendable { case duplicate, swappedCertificate, revoked, overLimit }

    @Test(arguments: Damage.allCases)
    func renewalRequiresExactlyOneFullListOfApprovedDevices(damage: Damage) async throws {
        let pair = try await RestorePair()
        let current = try await pair.confirm().alice
        try await pair.alice.fillDeviceList(to: 32)
        let next = try pair.alice.newPhone()
        let client = EncryptionCoordinator(vault: next.vault, remote: next) { throw RestoreError.unexpected }
        try #require(try await client.resolve().state.phase == .renewDevices(archive: current.archiveID))
        var damaged = await pair.server.state
        let owner = try #require(damaged.people[pair.alice.user])
        var devices = owner.devices
        switch damage {
        case .duplicate: devices[2] = devices[1]
        case .swappedCertificate: devices[2].certificate = devices[1].certificate
        case .revoked: devices[2].revokedAt = "2026-12-14T02:00:00.000Z"
        case .overLimit:
            let account = try #require(try owner.current())
            let secret = try #require(try next.vault.secret(for: current.archiveID, synchronized: true))
            let archive = try PersonalArchive.recover(account, userID: owner.userID, secret: secret)
            devices.append(try archive.certify(InstallationKeys()))
        }
        damaged.people[owner.userID] = EncryptionPerson(
            userID: owner.userID, accounts: owner.accounts, devices: devices, installation: owner.installation
        )
        await pair.server.rewind(damaged)
        await #expect(throws: ContentProtectionError.self) { try await client.resolve() }
        await #expect(throws: ContentProtectionError.self) {
            try await client.resolve(.renewDevices(archive: current.archiveID))
        }
        #expect(await next.board.requests.isEmpty)
        #expect(await pair.server.attempts.isEmpty)
    }

    private func checkRotation(
        _ next: ApprovingPhone, after old: EncryptionSession, renewed: EncryptionSession
    ) async throws {
        let account = await next.directory().account
        let receipt = try #require(try VaultReceipt(owner: account))
        #expect(receipt.evidence.kind == "rotate")
        #expect(receipt.account.archiveID == renewed.archiveID)
        #expect(receipt.account.archiveID != old.archiveID)
        let previous = try account.account(old.archiveID)
        #expect(receipt.account.generation == previous.generation + 1)
        let witness = try #require(receipt.evidence.previousDeviceID)
        #expect(old.signers[witness] == nil)
        #expect(renewed.signers[witness]?.retired == true)
        #expect(account.devices.filter { $0.revokedAt == nil }.map(\.id) == [renewed.identity.deviceID])
        #expect(account.devices.filter { $0.archiveID == old.archiveID }.count == 33)
    }

    private func checkPair(
        _ next: RestorePhone, with partner: RestorePhone, before old: EncryptionSession
    ) async throws {
        let other = try await partner.resolve()
        #expect(other.state.change == .partner)
        guard case .verify(let first) = try await next.resolve().state.phase,
              case .verify(let second) = other.state.phase,
              case .awaitingConfirmation = try await next.resolve(.verify(code: second)).state.phase else {
            throw RestoreError.unexpected
        }
        _ = try await partner.resolve(.verify(code: first))
        let restored = try await next.ready()
        #expect(restored.identity.epochID != old.identity.epochID)
        #expect(try await partner.ready().epochs == restored.epochs)
        for (id, key) in old.epochs { #expect(restored.epochs[id] == key) }
    }
}

private extension RestorePhone {
    func fillDeviceList(to count: Int) async throws {
        var state = await server.state
        let owner = try #require(state.people[user])
        let account = try #require(try owner.current())
        let vault = EncryptionVault(user: user, storage: storage)
        let secret = try #require(try vault.secret(for: account.archiveID, synchronized: false))
        let archive = try PersonalArchive.recover(account, userID: user, secret: secret)
        var devices = owner.devices
        let active = devices.filter { $0.archiveID == account.archiveID && $0.revokedAt == nil }
        for _ in active.count..<count {
            devices.append(try archive.certify(InstallationKeys()))
        }
        state.people[user] = EncryptionPerson(
            userID: user, accounts: owner.accounts, devices: devices, installation: owner.installation
        )
        await server.rewind(state)
    }

    func newPhone(cloud: Bool = true) throws -> ApprovingPhone {
        let replacement = RestorePhone(user: user, peer: peer, server: server)
        if cloud {
            for name in try storage.names(synchronized: true) {
                let item = try #require(try storage.read(name, synchronized: true))
                try replacement.storage.insert(item, name: name, synchronized: true)
            }
        }
        return ApprovingPhone(phone: replacement, board: ApprovalBoard(server: server))
    }
}
