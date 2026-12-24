import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Packets the service saved from elsewhere, reflected or rewound. None of
/// them verifies, and none draws a second answer from an honest phone.
struct TypedInvitationReplayTests {
    enum Source: CaseIterable, Sendable { case earlierInvitation, otherSlot }

    /// An earlier invitation between the same phones, or another slot with
    /// its own installations, completed its exchange. Each packet comes back.
    @Test(arguments: Source.allCases, [TypedInvitation.Message.Step.offer, .reply, .confirmation])
    func aPacketFromAnotherExchangeEndsBothWaits(
        source: Source, step: TypedInvitation.Message.Step
    ) async throws {
        let earlier = try await TypedInvitationFixture()
        let old = earlier.phones
        let offer = try await earlier.send(.offer, from: old.bob)
        try await earlier.deliver(offer)
        let reply = try await earlier.send(.reply, from: old.alice)
        try await earlier.deliver(reply)
        let confirmation = try await earlier.send(.confirmation, from: old.bob)
        let scenario = source == .earlierInvitation
            ? try await TypedInvitationFixture(on: old, locator: "3CDEF5")
            : try await TypedInvitationFixture()
        let phones = scenario.phones
        // The service relays the old bytes as if this exchange's phone sent them.
        func replay(_ frame: TypedInvitation.Message, as phone: RestorePhone) async throws {
            try await scenario.inject(frame.step, Data(base64Encoded: frame.packet), from: scenario.device(of: phone))
        }
        switch step {
        case .offer:
            try await replay(offer, as: phones.bob)
            // The route doesn't hold the joiner's own offer, so it never sends one.
            try await scenario.expectManual(phones.bob)
            try await scenario.deliver(scenario.send(.reply, from: phones.alice))
            try await replay(confirmation, as: phones.bob)
            try await scenario.deliver(scenario.send(.fail, from: phones.alice))
        case .reply:
            try await scenario.deliver(scenario.send(.offer, from: phones.bob))
            try await replay(reply, as: phones.alice)
            try await scenario.deliver(scenario.send(.fail, from: phones.bob))
        default:
            try await scenario.deliver(scenario.send(.offer, from: phones.bob))
            try await scenario.deliver(scenario.send(.reply, from: phones.alice))
            try await replay(confirmation, as: phones.bob)
            try await scenario.deliver(scenario.send(.fail, from: phones.alice))
        }
        try await scenario.expectBothManual()
    }

    /// The joiner's own point comes back as the reply, or the inviter's own
    /// tag comes back as the confirmation.
    @Test(arguments: [false, true])
    func aPhonesOwnPacketReflectedBackEndsBothWaits(onInviter: Bool) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let offer = try await scenario.send(.offer, from: phones.bob)
        try await scenario.deliver(offer)
        if onInviter {
            let reply = try await scenario.send(.reply, from: phones.alice)
            try await scenario.deliver(reply)
            let own = try #require(Data(base64Encoded: reply.packet)).suffix(64)
            try await scenario.inject(.confirmation, own, from: scenario.device(of: phones.bob))
            try await scenario.deliver(scenario.send(.fail, from: phones.alice))
        } else {
            let own = try #require(Data(base64Encoded: offer.packet)).suffix(32)
            let alice = try await scenario.device(of: phones.alice)
            try await scenario.inject(.reply, own + TypedInvitationAttacker.bytes(64), from: alice)
            try await scenario.deliver(scenario.send(.fail, from: phones.bob))
        }
        try await scenario.expectBothManual()
    }

    /// After a phone refused one guess, the service rewinds and offers the
    /// packet that would have verified, or a new guess. Neither is answered.
    @Test(arguments: [false, true])
    func rewindingAfterAFailCannotDrawASecondAnswer(onInviter: Bool) async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        let offer = try await scenario.send(.offer, from: phones.bob)
        try await scenario.deliver(offer)
        if onInviter {
            try await scenario.deliver(scenario.send(.reply, from: phones.alice))
            let bob = try await scenario.device(of: phones.bob)
            try await scenario.inject(.confirmation, TypedInvitationAttacker.bytes(64), from: bob)
            let report = try await scenario.send(.fail, from: phones.alice)
            let guess = try TypedInvitationAttacker.offer()
            try await scenario.rewrite { $0 = .init(id: $0.id, inviterDeviceID: $0.inviterDeviceID) }
            try await scenario.inject(.offer, guess, from: bob)
            try await scenario.expectManual(phones.alice, resending: report)
        } else {
            let honest = try await scenario.send(.reply, from: phones.alice)
            let packet = try #require(Data(base64Encoded: offer.packet))
            let alice = try await scenario.device(of: phones.alice)
            try await scenario.inject(.reply, TypedInvitationAttacker.reply(to: packet), from: alice)
            let report = try await scenario.send(.fail, from: phones.bob)
            try await scenario.deliver(honest)
            try await scenario.expectManual(phones.bob, resending: report)
        }
        #expect(await phones.server.state.epochs.isEmpty)
    }

    /// A phone that reported a failure stays on the manual check when the
    /// service withholds the report and shows the route from before the bad
    /// packet, or from before the offer. Only the same report goes out again.
    @Test(arguments: [false, true], [false, true])
    func aFailureStaysFinalWhenTheServiceRewindsTheRoute(onInviter: Bool, toTheStart: Bool) async throws {
        let scenario = try await TypedInvitationFixture(mistyped: !onInviter)
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        let reader = onInviter ? phones.alice : phones.bob
        if onInviter {
            let bob = try await scenario.device(of: phones.bob)
            try await scenario.inject(.confirmation, TypedInvitationAttacker.bytes(64), from: bob)
        }
        let report = try await scenario.send(.fail, from: reader)
        try await scenario.rewrite {
            $0 = toTheStart
                ? .init(id: $0.id, inviterDeviceID: $0.inviterDeviceID)
                : .init(
                    id: $0.id, inviterDeviceID: $0.inviterDeviceID, joinerDeviceID: $0.joinerDeviceID,
                    offer: $0.offer, reply: onInviter ? $0.reply : nil
                )
        }
        try await scenario.expectManual(reader, resending: report)
        try await scenario.expectManual(reader, resending: report)
    }
}

// MARK: - Sign-out and other accounts after the attempt is reserved

extension TypedInvitationReplayTests {
    /// Signing out removes the inviter's code. Signing back in cannot issue a
    /// new code for the same public lookup once a reply has been sent.
    @Test func theInviterCannotReissueALocatorAfterReplying() async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try await scenario.deliver(scenario.send(.reply, from: phones.alice))
        try EncryptionInvitationStore(phones.alice.storage).sweep(all: true)
        #expect(throws: ContentProtectionError.staleRevision) {
            try scenario.inviter.issue(scenario.issuer, locator: scenario.preview.code)
        }
        try await scenario.expectManual(phones.alice)
    }

    /// Another account signs in on the joining installation and enters the
    /// same full code, under any invitation the service chooses to show it.
    @Test func anotherAccountOnTheJoiningInstallationCannotGuessAgain() async throws {
        let scenario = try await TypedInvitationFixture()
        let phones = scenario.phones
        try await scenario.deliver(scenario.send(.offer, from: phones.bob))
        try EncryptionInvitationStore(phones.bob.storage).sweep(all: true)
        let other = TypedInvitationStore(store: .init(LifecycleStore(installation: phones.bob.storage)))
        let preview = EncryptionInvitationStore.Preview(
            id: UUID(), code: scenario.code.locator, expiresAt: .now.addingTimeInterval(600), inviterID: UUID()
        )
        let binding = try TypedInvitation.Binding(
            preview, slot: UUID(), device: UUID(), ownerHash: UUID().encryptionID.transcriptHash, role: .joiner
        )
        #expect(throws: ContentProtectionError.staleRevision) { try other.stage(scenario.code, binding: binding) }
        try await scenario.expectManual(phones.bob)
    }
}
