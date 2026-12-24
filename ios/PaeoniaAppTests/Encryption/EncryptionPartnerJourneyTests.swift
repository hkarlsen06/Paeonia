import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionPartnerJourneyTests {
    @Test func aDroppedReplyLetsTheOtherPhoneScanEvenAfterBothLeaveTheCheck() async throws {
        let phones = try await RestorePair()
        var alice = phones.alice
        alice.losesProposalReply = true
        let first = try await alice.resolve().state
        let scanner = try #require(first.comparison)
        let second = try await phones.bob.resolve().state
        let presenter = try #require(second.comparison)
        #expect(PartnerCheckRole.suggested(for: first, comparison: scanner, joined: false) == .scan)
        #expect(PartnerCheckRole.suggested(for: second, comparison: presenter, joined: true) == .show)
        let scan = try #require(scanner.scan(presenter.makeQR()))
        let interrupted = alice
        await #expect(throws: URLError.self) { try await interrupted.resolve(.confirmPartner(scan)) }
        let resumed = try await phones.alice.resolve().state
        let sender = try #require(resumed.comparison)
        #expect(PartnerCheckRole.suggested(for: resumed, comparison: sender, joined: false) == .reconnect)
        let pending = try await phones.bob.resolve().state
        let peer = try #require(pending.comparison)
        #expect(PartnerCheckRole.suggested(for: pending, comparison: peer, joined: true) == .scan)
        let retry = try #require(peer.scan(sender.makeQR()))
        _ = try await phones.bob.resolve(.confirmPartner(retry))
        let stillChecking = try await phones.alice.resolve().state
        let accepted = try #require(stillChecking.comparison)
        #expect(PartnerCheckRole.suggested(for: stillChecking, comparison: accepted, joined: false) == .reconnect)
        let ready = try await phones.bob.ready()
        let current = try #require(try await phones.bob.resolve().state.checkedPair?.comparison)
        let finalScan = try #require(accepted.scan(current.makeQR()))
        _ = try await phones.alice.resolve(.confirmPartner(finalScan))
        #expect(try await phones.alice.ready().identity.epochID == ready.identity.epochID)
    }

    @Test func oneScanAdvancesThePartnerButDoesNotMakeTheirDecision() async throws {
        let phones = try await RestorePair()
        let scanner = try #require(try await phones.alice.resolve().state.comparison)
        let presenter = try #require(try await phones.bob.resolve().state.comparison)
        var display = PartnerCheckJourney()
        display.show(presenter)
        let qr = try #require(display.displayedQR)
        var camera = PartnerCheckJourney()
        camera.scanned(qr, in: scanner)
        #expect(camera.page == .scanned)
        #expect(camera.deadline != nil)
        #expect(await phones.server.state.epochs.isEmpty)
        let proposal = try #require(camera.confirmation)
        _ = try await phones.alice.resolve(.confirmPartner(proposal))
        let pending = try #require(try await phones.bob.resolve().state.comparison)
        var abandoned = display
        abandoned.reset()
        abandoned.updated(from: presenter, to: pending)
        #expect(abandoned.page == .options)
        #expect(abandoned.displayedQR == nil)
        #expect(abandoned.confirmation == nil)
        display.updated(from: presenter, to: pending)
        #expect(display.page == .witnessed)
        #expect(display.displayedQR == nil)
        #expect(display.deadline == camera.deadline)
        #expect(await phones.server.state.epochs.first?.acceptance == nil)
        let consent = try #require(display.confirmation)
        _ = try await phones.bob.resolve(.confirmPartner(consent))
        let first = try await phones.alice.ready()
        let second = try await phones.bob.ready()
        #expect(first.epochs == second.epochs)
    }

    @Test func aCallContinuesOnlyForTheOriginalPartnerAndTheSameCode() async throws {
        let phones = try await RestorePair()
        let initial = try #require(try await phones.bob.resolve().state.comparison)
        var call = PartnerCheckJourney()
        call.reset(to: .call)
        var display = PartnerCheckJourney()
        display.show(initial)
        let first = try #require(try await phones.alice.resolve().state.comparison)
        _ = try await phones.alice.resolve(.confirmPartner(first.compared))
        let next = try #require(try await phones.bob.resolve().state.comparison)
        call.updated(from: initial, to: next)
        display.updated(from: initial, to: next)
        #expect(call.page == .call)
        #expect(display.page == .options)
        #expect(display.confirmation == nil)
        let other = try await RestorePair()
        let changed = try #require(try await other.bob.resolve().state.comparison)
        call.updated(from: next, to: changed)
        #expect(call.page == .options)
    }

    @Test func aRepeatCheckLetsThePartnerReadWhileTheOtherListens() async throws {
        let phones = try await RestorePair()
        _ = try await phones.confirm()
        let settled = try #require(try await phones.alice.resolve().state.checkedPair?.comparison)
        var listener = PartnerCheckJourney()
        listener.reset(to: .call)
        #expect(!listener.reads(as: .settings, hasProposal: false, comparison: settled))
        var partner = PartnerCheckJourney()
        partner.follow(PartnerCheckChoice.listen.complement, comparison: settled)
        #expect(partner.page == .call)
        #expect(partner.reads(as: .settings, hasProposal: false, comparison: settled))
        // Reconnecting still lets the accepted proposal decide who confirms.
        #expect(!partner.reads(as: .reconnect, hasProposal: false, comparison: settled))
    }

    @Test func anInvalidOrLateScanCannotEnableConfirmation() async throws {
        let phones = try await RestorePair()
        let alice = try #require(try await phones.alice.resolve().state.comparison)
        let bob = try #require(try await phones.bob.resolve().state.comparison)
        var journey = PartnerCheckJourney()
        journey.scanned(alice.makeQR(), in: alice)
        #expect(journey.page == .expired)
        journey.scanned(bob.makeQR(), in: alice)
        #expect(journey.confirmation == nil)
        journey.reset()
        journey.scanned(bob.makeQR(), in: alice)
        #expect(journey.page == .scanned)
        journey.reset(to: .expired)
        #expect(journey.confirmation == nil)
        #expect(journey.deadline == nil)
        #expect(await phones.server.state.epochs.isEmpty)
    }
}
