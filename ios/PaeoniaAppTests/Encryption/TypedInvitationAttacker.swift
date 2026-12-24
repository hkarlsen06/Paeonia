import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// What a dishonest service can make without the private group: valid points
/// under a guessed password, forged accounts and extra certified installations.
nonisolated enum TypedInvitationAttacker {
    static let guess = Data("ABCDEF".utf8)

    static func bytes(_ count: Int) -> Data { Data((0..<count).map { _ in UInt8.random(in: 0...255) }) }

    /// A well-formed offer from an installation that guesses the password.
    static func offer() throws -> Data {
        let session = bytes(16)
        let first = try TypedInvitation.Negotiation(
            role: .joiner, context: bytes(32), password: guess, session: session,
            randomness: bytes(64), peer: nil, tag: nil
        )
        return session + first.packet
    }

    /// A well-formed reply to a real offer, under a guessed password.
    static func reply(to offer: Data) throws -> Data {
        let answer = try TypedInvitation.Negotiation(
            role: .inviter, context: bytes(32), password: guess, session: offer.prefix(16),
            randomness: bytes(64), peer: offer.suffix(32), tag: nil
        )
        return answer.packet + (try #require(answer.confirmation))
    }
}

extension TypedInvitation.Route {
    /// The same route with the inviting side's device replaced.
    func answered(by inviter: UUID) -> Self {
        Self(
            id: id, inviterDeviceID: inviter, joinerDeviceID: joinerDeviceID, offer: offer, reply: reply,
            confirmation: confirmation, failed: failed
        )
    }
}

extension TypedInvitationFixture {
    enum Forgery: CaseIterable, Sendable { case account, installation }

    func device(of phone: RestorePhone) async throws -> UUID {
        try #require(await phones.server.state.people[phone.user]?.devices.first?.id)
    }

    /// Writes a packet into the shared route as if `device` had sent it.
    func inject(_ step: Frame.Step, _ packet: Data?, from device: UUID) async throws {
        let couple = try #require(await phones.server.state.couple)
        try await deliver(Frame(
            coupleID: couple, inviteID: preview.id, id: slot, deviceID: device, step: step,
            packet: packet?.base64EncodedString() ?? "-", signature: Data()
        ))
    }

    func rewrite(_ change: (inout TypedInvitation.Route) -> Void) async throws {
        var state = await phones.server.state
        var route = try #require(state.privateInvite?.typed)
        change(&route)
        state.privateInvite?.typed = route
        await phones.server.rewind(state)
    }

    /// A view that swaps `phone`'s account, or adds another of its installations,
    /// and names the substitute as that side's device in the route.
    func forge(_ phone: RestorePhone, _ forgery: Forgery) async throws -> View {
        let inviting = phone.user == preview.inviterID
        let person: EncryptionPerson
        let device: UUID
        switch forgery {
        case .account:
            person = try await impostor(of: phone)
            device = try #require(person.devices.first?.id)
        case .installation:
            (person, device) = try await extraInstallation(of: phone)
        }
        return { state in
            state.people[person.userID] = person
            if inviting {
                let route = state.privateInvite?.typed?.answered(by: device)
                state.privateInvite?.typed = route
            } else {
                state.privateInvite?.typed?.joinerDeviceID = device
            }
        }
    }

    /// The same user ID behind an account key the service made for itself.
    func impostor(of phone: RestorePhone) async throws -> EncryptionPerson {
        let forger = RestorePhone(user: phone.user, peer: phone.peer, server: RestoreDirectory())
        _ = try await forger.resolve(.create)
        return try #require(await forger.server.state.people[phone.user])
    }

    /// Another installation that the phone's own account really certified,
    /// as an attacker who can sign in to that account may add.
    func extraInstallation(of phone: RestorePhone) async throws -> (EncryptionPerson, UUID) {
        let owner = try #require(await phones.server.state.people[phone.user])
        let account = try #require(try owner.current())
        let vault = EncryptionVault(user: phone.user, storage: phone.storage)
        let secret = try #require(try vault.secret(for: account.archiveID, synchronized: false))
        let archive = try PersonalArchive.recover(account, userID: phone.user, secret: secret)
        let device = try archive.certify(InstallationKeys())
        let person = EncryptionPerson(
            userID: phone.user, accounts: owner.accounts, devices: owner.devices + [device],
            installation: owner.installation
        )
        return (person, device.id)
    }

    /// Neither phone holds a key from this invitation, and nothing waits on it.
    func expectBothManual() async throws {
        try await expectManual(phones.alice)
        try await expectManual(phones.bob)
        #expect(await phones.server.state.epochs.isEmpty)
    }
}
