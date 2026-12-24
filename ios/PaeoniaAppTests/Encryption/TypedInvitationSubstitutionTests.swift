import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// The service can show each phone a different directory. A substituted key,
/// session, deployment or expiry never verifies, and a phone that committed
/// to one transcript never starts a second one.
struct TypedInvitationSubstitutionTests {
    @Test(arguments: TypedInvitationFixture.Forgery.allCases)
    func aForgedInviterBeforeTheOfferEndsBothWaits(forgery: TypedInvitationFixture.Forgery) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let forged = try await scenario.forge(phones.alice, forgery)
        try await scenario.deliver(scenario.send(.offer, from: phones.bob, seeing: forged))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        try await scenario.deliver(scenario.send(.fail, from: phones.bob, seeing: forged))
        try await scenario.expectBothManual()
        try await scenario.expectManual(phones.bob, seeing: forged)
    }

    @Test(arguments: TypedInvitationFixture.Forgery.allCases)
    func aForgedJoinerBeforeTheReplyEndsBothWaits(forgery: TypedInvitationFixture.Forgery) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        let forged = try await scenario.forge(phones.bob, forgery)
        try await scenario.deliver(scenario.send(.reply, from: phones.alice, seeing: forged))
        try await scenario.deliver(scenario.send(.fail, from: phones.bob))
        try await scenario.expectBothManual()
        try await scenario.expectManual(phones.alice, seeing: forged)
    }

    /// After the joiner's offer or the inviter's reply, a changed partner key
    /// stops that phone. It sends no second offer, reply or confirmation.
    @Test(arguments: TypedInvitationFixture.Forgery.allCases, [false, true])
    func aForgedPartnerAfterCommittingStopsThatPhone(
        forgery: TypedInvitationFixture.Forgery, onInviter: Bool
    ) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        let reader = onInviter ? phones.alice : phones.bob
        let forged = try await scenario.forge(onInviter ? phones.bob : phones.alice, forgery)
        try await scenario.expectManual(reader, seeing: forged)
        let other = try await (onInviter ? phones.bob : phones.alice).resolve()
        #expect(other.session?.identity.epochID == nil)
        #expect(other.state.canCheckInstead)
    }

    @Test(arguments: [false, true])
    func aChangedSessionIDInTheOfferNeverVerifies(joinerSeesIt: Bool) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let offer = try await scenario.send(.offer, from: phones.bob)
        let original = try #require(Data(base64Encoded: offer.packet))
        try await scenario.deliver(offer)
        try await scenario.rewrite { $0.offer?[3] ^= 1 }
        if joinerSeesIt {
            // The route no longer carries the joiner's own offer.
            try await scenario.expectManual(phones.bob)
            try await scenario.deliver(scenario.send(.reply, from: phones.alice))
            try await scenario.expectManual(phones.bob)
            return
        }
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        let honest: TypedInvitationFixture.View = { $0.privateInvite?.typed?.offer = original }
        try await scenario.deliver(scenario.send(.fail, from: phones.bob, seeing: honest))
        try await scenario.expectBothManual()
    }

    @Test func eachPhoneOnAnotherDeploymentEndsBothWaits() async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        TypedInvitationFixture.deployments.withLock { $0[phones.bob.user] = "https://other.invalid/" }
        defer { TypedInvitationFixture.deployments.withLock { $0[phones.bob.user] = nil } }
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        try await scenario.deliver(scenario.send(.fail, from: phones.bob))
        try await scenario.expectBothManual()
    }

    @Test func aMissingDeploymentNeverSendsAnOffer() async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        TypedInvitationFixture.deployments.withLock { $0[phones.bob.user] = "" }
        defer { TypedInvitationFixture.deployments.withLock { $0[phones.bob.user] = nil } }
        try await scenario.expectManual(phones.bob)
    }

    /// The service's expiry must name the second each phone bound locally.
    @Test(arguments: [-1.0, 1.0])
    func aRouteExpiryOneSecondOffNeverStartsTheExchange(shift: TimeInterval) async throws {
        let scenario = try await TypedInvitationFixture()
        let moved = scenario.recipient.expiresAt.addingTimeInterval(shift)
        var state = await scenario.phones.server.state
        state.privateInvite = try #require(state.privateInvite).expiring(moved)
        await scenario.phones.server.rewind(state)
        try await scenario.expectBothManual()
    }

    /// The joiner was shown an expiry one second later than the inviter
    /// issued. Each phone sees a route that agrees with its own record.
    @Test func expiriesOneSecondApartEndBothWaits() async throws {
        let scenario = try await TypedInvitationFixture(joinerExpiryShift: 1)
        let phones = scenario.phones
        try #require(scenario.recipient.expires == scenario.issuer.expires + 1)
        let later = scenario.recipient.expiresAt
        let shown: TypedInvitationFixture.View = { state in
            state.privateInvite = state.privateInvite?.expiring(later)
        }
        try await scenario.deliver(scenario.send(.offer, from: phones.bob, seeing: shown))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        try await scenario.deliver(scenario.send(.fail, from: phones.bob, seeing: shown))
        try await scenario.expectBothManual()
    }
}

extension PrivateInvitationRoute {
    func expiring(_ date: Date) -> Self {
        Self(
            id: id, inviterID: inviterID, joinerID: joinerID,
            expiresAt: date.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true)), typed: typed
        )
    }
}
