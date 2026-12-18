import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

/// A new personal key signs out the person's other installations first, the way
/// removing devices does. A plain sign-out takes one installation off the list.
nonisolated struct EncryptionInstallationSignOutTests {
    /// Counts how often a replacement asked Clerk to end the other sign-ins.
    nonisolated final class SignIns: Sendable {
        private let state = Mutex((calls: 0, fails: false))

        var calls: Int { state.withLock { $0.calls } }
        func fail(_ fails: Bool) { state.withLock { $0.fails = fails } }

        func end() throws {
            let fails = state.withLock { value in
                value.calls += 1
                return value.fails
            }
            if fails { throw RestoreError.unexpected }
        }
    }

    @Test func startingOverSignsOutTheOtherInstallationsBeforeTheNewKeyExists() async throws {
        let pair = try await RestorePair()
        let before = try await pair.confirm().alice
        let phone = RestorePhone(user: pair.alice.user, peer: pair.bob.user, server: pair.server)
        let signIns = SignIns()
        let client = EncryptionCoordinator(
            vault: EncryptionVault(user: phone.user, storage: phone.storage), remote: phone,
            endOtherSignIns: { try signIns.end() }
        )
        try #require(try await client.resolve().state.phase == .recovery(partnerAvailable: true))
        let attempts = await pair.server.attempts

        signIns.fail(true)
        await #expect(throws: RestoreError.self) { try await client.resolve(.startOver) }
        #expect(signIns.calls == 1)
        #expect(await pair.server.attempts == attempts)
        #expect(try await pair.alice.ready().archiveID == before.archiveID)

        signIns.fail(false)
        let reset = try await client.resolve(.startOver)
        guard case .verify = reset.state.phase else { throw RestoreError.unexpected }
        #expect(signIns.calls == 2)
        #expect(await pair.server.attempts == attempts + [.replace])
        #expect(try await pair.alice.resolve().state.keyWasReplaced)
    }

    @Test func startingOverDuringARepairSignsOutTheOtherInstallationsFirst() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let snapshot = await pair.server.state
        _ = try await pair.alice.resolve(.rotate)
        let tablet = try copiedCloud(from: pair.alice)
        await pair.server.rewind(snapshot)
        let signIns = SignIns()
        let client = EncryptionCoordinator(
            vault: EncryptionVault(user: tablet.user, storage: tablet.storage), remote: tablet,
            endOtherSignIns: { try signIns.end() }
        )
        guard case .missingRepairKey(let offer) = try await client.resolve().state.phase else {
            throw RestoreError.unexpected
        }

        signIns.fail(true)
        await #expect(throws: RestoreError.self) {
            try await client.resolve(.replaceDuringRepair(offer))
        }
        #expect(signIns.calls == 1)
        #expect(await pair.server.attempts.isEmpty)

        signIns.fail(false)
        guard case .verify = try await client.resolve(.replaceDuringRepair(offer)).state.phase else {
            throw RestoreError.unexpected
        }
        #expect(signIns.calls == 2)
        #expect(await pair.server.attempts == [.restoreArchives])
    }

    @Test func aKeyFromThePartnersApprovalSignsOutTheOtherInstallationsBeforeItIsUsed() async throws {
        let pair = try await RestorePair()
        let before = try await pair.confirm()
        let board = ApprovalBoard(server: pair.server)
        let alice = ApprovingPhone(phone: pair.alice, board: board)
        let fresh = ApprovingPhone(
            phone: RestorePhone(user: pair.bob.user, peer: pair.alice.user, server: pair.server), board: board
        )
        let signIns = SignIns()
        let phone = fresh.coordinator(endOtherSignIns: { try signIns.end() })
        _ = try await phone.resolve()
        guard case .request(let code, _, .released) = try await phone.resolve(.request(.released)).state.phase else {
            throw RestoreError.unexpected
        }
        let request = try #require(try await alice.resolve().state.requests.first).id
        _ = try await alice.resolve(.approve(request: request, code: code))

        signIns.fail(true)
        await #expect(throws: RestoreError.self) { try await phone.resolve() }
        #expect(signIns.calls == 1)
        #expect(await board.replacements.isEmpty)
        #expect(try await pair.bob.ready().archiveID == before.bob.archiveID)

        signIns.fail(false)
        guard case .verify = try await phone.resolve().state.phase else { throw RestoreError.unexpected }
        #expect(signIns.calls == 2)
        #expect(await board.replacements.count == 1)
        #expect(try await pair.bob.resolve().state.keyWasReplaced)
        // Alice keeps her key and only checks Bob's new one.
        let partner = try await alice.resolve()
        #expect(partner.state.devices.map(\.id) == [before.alice.identity.deviceID])
        guard case .verify = partner.state.phase else { throw RestoreError.unexpected }
    }

    @Test func anApprovedKeyResumedAfterARelaunchSignsOutTheOtherInstallationsAgain() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let board = ApprovalBoard(server: pair.server)
        let alice = ApprovingPhone(phone: pair.alice, board: board)
        let fresh = ApprovingPhone(
            phone: RestorePhone(user: pair.bob.user, peer: pair.alice.user, server: pair.server), board: board
        )
        let phone = fresh.coordinator()
        _ = try await phone.resolve()
        guard case .request(let code, _, .released) = try await phone.resolve(.request(.released)).state.phase else {
            throw RestoreError.unexpected
        }
        let request = try #require(try await alice.resolve().state.requests.first).id
        _ = try await alice.resolve(.approve(request: request, code: code))
        await board.loseNextReplacement()
        await #expect(throws: ApprovalBoard.Lost.self) { try await phone.resolve() }

        // Another installation may have signed in while the app was closed.
        let signIns = SignIns()
        let restarted = fresh.coordinator(endOtherSignIns: { try signIns.end() })
        guard case .verify = try await restarted.resolve().state.phase else { throw RestoreError.unexpected }
        #expect(signIns.calls == 1)
        #expect(await board.replacements.count == 2)
    }

    @Test func aSignedOutInstallationLeavesTheListUntilItSignsInAgain() async throws {
        let pair = try await RestorePair()
        let phone = try await pair.confirm().alice
        let tablet = try ApprovingPhone(phone: copiedCloud(from: pair.alice), board: ApprovalBoard(server: pair.server))
        let added = try await tablet.resolve()
        try #require(added.state.phase == .ready)
        let tabletID = try #require(added.state.devices.first(where: \.current)?.id)
        let both = Set([phone.identity.deviceID, tabletID])
        #expect(try await Set(pair.alice.resolve().state.devices.map(\.id)) == both)

        // The phone that holds the relationship key signs out, with its keys still open.
        let keys = PaeoniaEncryption.inMemory()
        keys.install(phone)
        try await pair.server.mark(keys.signOutStatement(), for: pair.alice.user)

        let listed = try await tablet.resolve()
        #expect(listed.state.phase == .ready)
        #expect(listed.state.devices.map(\.id) == [tabletID])
        #expect(listed.session?.identity.epochID == phone.identity.epochID)
        let partner = try await pair.bob.resolve()
        #expect(partner.state.phase == .ready)
        #expect(partner.session?.identity.epochID == phone.identity.epochID)

        // Signing in again on the phone, with the keys it kept, lists it again.
        let back = try await pair.alice.resolve()
        #expect(back.state.phase == .ready)
        #expect(back.session?.identity == phone.identity)
        #expect(Set(back.state.devices.map(\.id)) == both)
        #expect(try await Set(tablet.resolve().state.devices.map(\.id)) == both)
    }

    @Test func aRefreshWhileSigningOutKeepsTheInstallationOffTheList() async throws {
        let pair = try await RestorePair()
        let phone = try await pair.confirm().alice
        let tablet = try ApprovingPhone(phone: copiedCloud(from: pair.alice), board: ApprovalBoard(server: pair.server))
        let tabletID = try #require(try await tablet.resolve().state.devices.first(where: \.current)?.id)

        let keys = PaeoniaEncryption.inMemory()
        keys.install(phone)
        try await pair.server.mark(keys.signOutStatement(), for: pair.alice.user)
        keys.beginSignOut()

        // The directory changes before the sign-out ends, and the phone resolves again.
        let signingOut = EncryptionCoordinator(
            vault: EncryptionVault(user: pair.alice.user, storage: pair.alice.storage), remote: pair.alice,
            endOtherSignIns: {}, signingOut: { keys.isSigningOut }
        )
        _ = try await signingOut.resolve()
        #expect(try await tablet.resolve().state.devices.map(\.id) == [tabletID])

        // The sign-out's purge clears the mark, so the next sign-in lists it again.
        try keys.purge()
        _ = try await signingOut.resolve()
        #expect(try await Set(tablet.resolve().state.devices.map(\.id)) == [phone.identity.deviceID, tabletID])
    }

    /// Another installation of the same person, with what iCloud Keychain synchronized.
    private func copiedCloud(from source: RestorePhone) throws -> RestorePhone {
        let copy = RestorePhone(user: source.user, peer: source.peer, server: source.server)
        for name in try source.storage.names(synchronized: true) {
            let data = try #require(try source.storage.read(name, synchronized: true))
            try copy.storage.insert(data, name: name, synchronized: true)
        }
        return copy
    }
}
