import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct PartnerChoiceTests {
    @Test func anUnauthenticatedScreenChoiceNeverOpensContentOrConfirmsACheck() async throws {
        let pair = try await RestorePair()
        let firstState = try await pair.alice.resolve()
        let secondState = try await pair.bob.resolve()
        let alice = try #require(firstState.session)
        let bob = try #require(secondState.session)
        let first = try #require(firstState.state.comparison)
        let second = try #require(secondState.state.comparison)
        let channel = first.guideChannel(settings: false)
        let receiver = second.guideChannel(settings: false)
        #expect(channel.scope == receiver.scope)
        #expect(channel.scope != second.guideChannel(settings: true).scope)
        #expect(alice.identity.epochID == nil)
        #expect(bob.identity.epochID == nil)
        for choice in PartnerCheckChoice.allCases {
            let command = try channel.command(for: choice, session: alice)
            let packet = try #require(command.choice)
            #expect(packet.sealed.count == 29)
            #expect(try receiver.received(packet, session: bob) == choice.complement)
            #expect(throws: (any Error).self) { try channel.received(packet, session: alice) }
            let wrong = second.guideChannel(settings: true)
            #expect(throws: (any Error).self) { try wrong.received(packet, session: bob) }
            let moved = PartnerCheckChannel.Choice(id: UUID(), deviceID: packet.deviceID, sealed: packet.sealed)
            #expect(throws: (any Error).self) { try receiver.received(moved, session: bob) }
            let damaged = PartnerCheckChannel.Choice(
                id: packet.id, deviceID: packet.deviceID, sealed: Data(repeating: 0, count: 29)
            )
            #expect(throws: (any Error).self) { try receiver.received(damaged, session: bob) }
            var journey = PartnerCheckJourney()
            journey.follow(choice, comparison: second)
            #expect(journey.confirmation == nil)
            #expect(journey.page != .options)
            #expect(journey.page != .checked)
            #expect((journey.displayedQR != nil) == (choice == .show))
        }
        #expect(try await pair.bob.resolve().state.comparison == second)
    }

    @Test func signedChoicesExpireAndCannotCrossAccounts() async throws {
        let pair = try await RestorePair()
        let firstState = try await pair.alice.resolve()
        let secondState = try await pair.bob.resolve()
        let otherPair = try await RestorePair()
        let other = try #require(try await otherPair.bob.resolve().session)
        let receiver = try #require(secondState.state.comparison).guideChannel(settings: false)
        let channel = try #require(firstState.state.comparison).guideChannel(settings: false)
        let alice = try #require(firstState.session)
        let bob = try #require(secondState.session)
        let now = Date.now
        let request = try channel.command(for: .scan, session: alice, now: now)
        let packet = try #require(request.choice)
        #expect(throws: (any Error).self) { try receiver.received(packet, session: other) }
        #expect(throws: (any Error).self) { try channel.command(for: .scan, session: other) }
        #expect(throws: (any Error).self) {
            try receiver.received(packet, session: bob, now: now.addingTimeInterval(631))
        }
        let cancel = try receiver.dismiss(packet.id, session: bob)
        #expect(cancel.choice == nil)
        #expect(cancel.id == packet.id)
        try cancel.transcript.verify(signature: cancel.signature, key: bob.signingKey.publicKey)
        try request.transcript.verify(signature: request.signature, key: alice.signingKey.publicKey)
    }

    @Test func navigationDoesNotReplaceAPendingDecisionOrRestartADismissedCheck() async throws {
        let pair = try await RestorePair()
        let firstState = try #require(try await pair.alice.resolve().state.comparison)
        let secondState = try #require(try await pair.bob.resolve().state.comparison)
        var journey = PartnerCheckJourney()
        journey.follow(.scan, comparison: firstState, scanning: true)
        #expect(journey.page == .options)
        journey.follow(.scan, comparison: firstState)
        #expect(journey.page == .readyToScan)
        #expect(journey.displayedQR == nil)
        journey.scanned(secondState.makeQR(), in: firstState)
        #expect(journey.page == .scanned)
        journey.follow(.read, comparison: firstState)
        #expect(journey.page == .scanned)
        journey.reset(to: .mismatch)
        journey.follow(.show, comparison: firstState)
        #expect(journey.page == .mismatch)
        journey.reset()
        journey.follow(.listen, comparison: firstState)
        #expect(journey.page == .call)
        #expect(journey.reading == false)
        journey.reset()
        #expect(journey.reading == nil)
    }
}
