import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionPartnerComparisonTests {
    @Test func oneScanNeedsBothPeopleToConfirm() async throws {
        let phones = try await RestorePair()
        let alice = try await phones.alice.pendingComparison()
        let bob = try await phones.bob.pendingComparison()
        let shown = bob.makeQR()
        let scan = try #require(alice.scan(shown))
        #expect(bob.reply(to: shown) == nil)
        #expect(await phones.server.state.epochs.isEmpty)
        try phones.alice.expectNoPairPin()

        let sent = try await phones.alice.resolve(.confirmPartner(scan))
        guard case .awaitingConfirmation = sent.state.phase else { throw RestoreError.unexpected }
        #expect(sent.state.scannedHere)
        #expect(sent.session?.identity.epochID == nil)
        #expect(sent.state.checkedPair == nil)
        let waiting = try #require(sent.state.comparison)
        #expect(waiting.reply(to: shown) == nil)
        let proposal = try #require(await phones.server.state.epochs.first)
        try expectSecretAbsent(shown, from: proposal)

        let pending = try await phones.bob.pendingComparison()
        let reply = try #require(pending.reply(to: shown))
        #expect(pending.reply(to: bob.makeQR()) == nil)
        #expect(pending.reply(to: waiting.makeQR()) == nil)
        #expect(await phones.server.state.epochs.first?.acceptance == nil)
        try phones.bob.expectNoPairPin()

        let accepted = try await phones.bob.resolve(.confirmPartner(reply))
        #expect(accepted.state.phase == .ready)
        #expect(accepted.state.comparison == nil)
        let checked = try #require(accepted.state.checkedPair?.comparison)
        #expect(checked.reply(to: shown) == nil)
        #expect(checked.safetyCode == alice.safetyCode)
        let first = try await phones.alice.ready()
        let second = try await phones.bob.ready()
        #expect(first.identity.epochID == proposal.id)
        #expect(first.epochs == second.epochs)
    }

    @Test func aLostDisplayCanBeRecoveredByScanningTheWaitingPhone() async throws {
        let phones = try await RestorePair()
        let alice = try await phones.alice.pendingComparison()
        let bob = try await phones.bob.pendingComparison()
        let previous = alice.makeQR()
        let stale = try #require(bob.scan(previous))
        let scan = try #require(alice.scan(bob.makeQR()))
        _ = try await phones.alice.resolve(.confirmPartner(scan))
        let proposal = try #require(await phones.server.state.epochs.first)

        let waiting = try await phones.alice.pendingComparison()
        let restarted = try await phones.bob.pendingComparison()
        #expect(restarted.reply(to: restarted.makeQR()) == nil)
        #expect(restarted.scan(previous) == nil)
        try await phones.bob.rejectConfirmation(stale)
        let rescan = try #require(restarted.scan(waiting.makeQR()))
        try phones.bob.expectNoPairPin()
        _ = try await phones.bob.resolve(.confirmPartner(rescan))
        #expect(try await phones.alice.ready().identity.epochID == proposal.id)
        #expect(try await phones.bob.ready().identity.epochID == proposal.id)
    }

    @Test func aReplyOnlyApprovesTheExactSignedProposal() async throws {
        let phones = try await RestorePair()
        let before = await phones.server.state
        let shown = try await phones.bob.pendingComparison().makeQR()
        let sender = try await phones.alice.resolve()
        let alice = try #require(sender.state.comparison)
        let scan = try #require(alice.scan(shown))
        var interrupted = phones.alice
        interrupted.losesProposalReply = true
        await #expect(throws: URLError.self) { try await interrupted.resolve(.confirmPartner(scan)) }
        let original = try await phones.bob.pendingComparison()
        let reply = try #require(original.reply(to: shown))
        var damaged = await phones.server.state
        damaged.epochs[0].signature[0] ^= 1
        await phones.server.rewind(damaged)
        let unverified = try? await phones.bob.resolve()
        #expect(unverified?.state.comparison?.reply(to: shown) == nil)
        try await phones.bob.rejectConfirmation(reply)

        // Even the real signer cannot reuse the proof for a different proposal.
        let signer = try #require(sender.session).signingKey
        var wraps = try JSONDecoder().decode([String: String].self, from: damaged.epochs[0].envelope)
        wraps["creator"] = wraps["recipient"]
        damaged.epochs[0].envelope = try JSONEncoder().encode(wraps)
        damaged.epochs[0].signature = try damaged.epochs[0].transcript.signed(by: signer)
        await phones.server.rewind(damaged)
        let replay = try await phones.bob.pendingComparison()
        #expect(replay.reply(to: shown) == nil)

        await phones.server.rewind(before)
        try await phones.bob.rejectConfirmation(reply)
        // Retrying the same scan after a lost reply signs another valid proposal.
        _ = try await phones.alice.resolve(.confirmPartner(scan))
        let replacement = try await phones.bob.pendingComparison()
        let fresh = try #require(replacement.reply(to: shown))
        try await phones.bob.rejectConfirmation(reply)
        _ = try await phones.bob.resolve(.confirmPartner(fresh))
        _ = try await phones.alice.ready()
    }

    @Test func manualComparisonShowsBothFullFingerprintsAndRequiresAFreshTap() async throws {
        let phones = try await RestorePair()
        let alice = try await phones.alice.pendingComparison()
        let bob = try await phones.bob.pendingComparison()
        #expect(alice.safetyCode == bob.safetyCode)
        let groups = alice.safetyCode.components(separatedBy: " ")
        #expect(groups.count == 16)
        let displayed = [0, 1].map { start in
            stride(from: start, to: groups.count, by: 2).map { groups[$0] }.joined(separator: " ")
        }
        let pair = try await phones.alice.directory().activePair()
        let expected = try [pair.code(from: phones.alice.user), pair.code(from: phones.bob.user)]
        #expect(displayed == expected.sorted())

        let shown = bob.makeQR()
        _ = try await phones.alice.resolve(.confirmPartner(alice.compared))
        try await phones.bob.rejectConfirmation(bob.compared)
        let pending = try await phones.bob.pendingComparison()
        #expect(pending.reply(to: shown) == nil)
        #expect(pending.safetyCode == alice.safetyCode)
        let accepted = try await phones.bob.resolve(.confirmPartner(pending.compared))
        let peer = try #require(accepted.state.checkedPair?.comparison)
        let checked = try #require(try await phones.alice.resolve().state.checkedPair?.comparison)
        #expect(checked.safetyCode == alice.safetyCode)
        #expect(checked.scan(peer.makeQR()) != nil)
    }

    @Test(arguments: [true, false])
    func changingTheCoupleOrPartnerKeyCancelsBothChecks(newCouple: Bool) async throws {
        let phones = try await RestorePair()
        let alice = try await phones.alice.pendingComparison()
        let bob = try await phones.bob.pendingComparison()
        let shown = bob.makeQR()
        let scan = try #require(alice.scan(shown))
        if newCouple {
            var snapshot = await phones.server.state
            snapshot.couple = UUID()
            await phones.server.rewind(snapshot)
        } else {
            _ = try await phones.bob.resolve(.rotate)
        }
        let current = try await phones.alice.pendingComparison()
        let partner = try await phones.bob.pendingComparison()
        #expect(current.safetyCode == partner.safetyCode)
        if newCouple {
            #expect(current.safetyCode == alice.safetyCode)
        } else {
            #expect(current.safetyCode != alice.safetyCode)
        }
        #expect(current.scan(shown) == nil)
        #expect(alice.scan(partner.makeQR()) == nil)
        try await phones.alice.rejectConfirmation(scan)
        try await phones.alice.rejectConfirmation(alice.compared)
        try await phones.bob.rejectConfirmation(bob.compared)
        #expect(await phones.server.state.epochs.isEmpty)
    }

    @Test func aScanRejectsTheWrongDirectionDamageAndExpiry() async throws {
        let phones = try await RestorePair()
        let alice = try await phones.alice.pendingComparison()
        let bob = try await phones.bob.pendingComparison()
        let shown = bob.makeQR()
        #expect(shown != bob.makeQR())
        #expect(bob.scan(shown) == nil)
        #expect(alice.scan(bob.makeQR(now: Date(timeIntervalSinceNow: -600))) == nil)
        let valid = try #require(alice.scan(shown))
        var damaged = try #require(Data(base64Encoded: shown))
        damaged[0] ^= 1
        #expect(alice.scan(damaged.base64EncodedString()) == nil)
        try await phones.bob.rejectConfirmation(valid)
        #expect(await phones.server.state.epochs.isEmpty)
    }

    private func expectSecretAbsent(_ shown: String, from proposal: RelationshipEpoch) throws {
        let raw = try #require(Data(base64Encoded: shown))
        let secret = raw.prefix(16)
        let fields = try JSONDecoder().decode([String: String].self, from: proposal.envelope)
        #expect(!proposal.envelope.contains(secret))
        for value in fields.values {
            #expect(!value.contains(shown))
            if let data = Data(base64Encoded: value) { #expect(!data.contains(secret)) }
        }
    }
}

private extension RestorePhone {
    func pendingComparison() async throws -> PartnerComparison {
        try #require(try await resolve().state.comparison)
    }

    func expectNoPairPin() throws {
        let vault = EncryptionVault(user: user, storage: storage)
        let pins = try vault.pins()
        #expect(pins.allSatisfy { $0.couple == nil })
    }

    func rejectConfirmation(_ confirmation: PartnerConfirmation) async throws {
        let before = await server.attempts
        await #expect(throws: (any Error).self) { try await resolve(.confirmPartner(confirmation)) }
        #expect(await server.attempts == before)
        try expectNoPairPin()
    }
}
