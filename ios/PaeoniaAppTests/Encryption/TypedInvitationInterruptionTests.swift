import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Events in the middle of an exchange that the phones can see for themselves,
/// even when the service keeps the route open.
struct TypedInvitationInterruptionTests {
    enum Answerer: CaseIterable, Sendable { case joiningAccount, invitingAccount, uncertified }

    /// Another installation answers in place of the one that holds the code.
    @Test(arguments: Answerer.allCases)
    func aThirdInstallationAnsweringEndsBothWaits(answerer: Answerer) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let owner = answerer == .invitingAccount ? phones.alice : phones.bob
        let (person, third) = answerer == .uncertified
            ? try await scenario.uncertifiedInstallation(of: owner)
            : try await scenario.extraInstallation(of: owner)
        // A device the account never certified would break that account's own
        // directory, so only the partner is shown it.
        let listed: TypedInvitationFixture.View = { $0.people[person.userID] = person }
        if answerer != .uncertified {
            var state = await phones.server.state
            try listed(&state)
            if answerer == .invitingAccount {
                let route = state.privateInvite?.typed?.answered(by: third)
                state.privateInvite?.typed = route
            }
            await phones.server.rewind(state)
        }
        switch answerer {
        case .joiningAccount:
            try await scenario.inject(.offer, TypedInvitationAttacker.offer(), from: third)
            try await scenario.expectManual(phones.bob)
            try await scenario.deliver(scenario.send(.reply, from: phones.alice))
            try await scenario.inject(.confirmation, TypedInvitationAttacker.bytes(64), from: third)
            try await scenario.deliver(scenario.send(.fail, from: phones.alice))
        case .invitingAccount:
            try await scenario.expectManual(phones.alice)
            let offer = try await scenario.send(.offer, from: phones.bob)
            try await scenario.deliver(offer)
            let packet = try #require(Data(base64Encoded: offer.packet))
            try await scenario.inject(.reply, TypedInvitationAttacker.reply(to: packet), from: third)
            try await scenario.deliver(scenario.send(.fail, from: phones.bob))
        case .uncertified:
            try await scenario.inject(.offer, TypedInvitationAttacker.offer(), from: third)
            try await scenario.expectManual(phones.alice, seeing: listed)
        }
        try await scenario.expectBothManual()
    }

    /// The invitation runs out between the reply and the confirmation. The
    /// service keeps showing the route, but neither phone continues.
    @Test func anExpiryInTheMiddleEndsBothWaits() async throws {
        let scenario = try await TypedInvitationFixture(expiresIn: 3)
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        let remaining = scenario.recipient.expiresAt.timeIntervalSinceNow
        try await Task.sleep(for: .seconds(max(remaining, 0) + 0.25))
        try await scenario.expectBothManual()
    }

    /// The inviting account replaces its key after the offer or after the
    /// reply. The service keeps the old route; both phones stop anyway.
    @Test(arguments: [false, true])
    func anIssuerRotationInTheMiddleEndsBothWaits(afterReply: Bool) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        if afterReply { try await scenario.deliver(scenario.send(.reply, from: phones.alice)) }
        _ = try await phones.alice.resolve(.rotate)
        await phones.server.rewind(await phones.server.state)
        try await scenario.expectBothManual()
    }

    /// Before the joiner commits, an inviting key that changed is not the one
    /// the code was issued under, so the joiner never sends an offer.
    @Test func anIssuerRotationBeforeTheOfferNeverStartsTheExchange() async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        _ = try await phones.alice.resolve(.rotate)
        await phones.server.rewind(await phones.server.state)
        try await scenario.expectBothManual()
    }
}

extension TypedInvitationFixture {
    /// An installation listed under the phone's user ID whose certificate
    /// comes from a key that account never had.
    func uncertifiedInstallation(of phone: RestorePhone) async throws -> (EncryptionPerson, UUID) {
        let owner = try #require(await phones.server.state.people[phone.user])
        let device = try #require(try await impostor(of: phone).devices.first)
        let person = EncryptionPerson(
            userID: phone.user, accounts: owner.accounts, devices: owner.devices + [device],
            installation: owner.installation
        )
        return (person, device.id)
    }
}
