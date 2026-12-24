import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionProposalRestoreTests {
    @Test func aLostReplyAndRecheckKeepTheExactProposalForALaterRewind() async throws {
        let pair = try await RestorePair()
        let before = await pair.server.state
        let code = try await pair.bob.displayedCode()
        var interrupted = pair.alice
        interrupted.losesProposalReply = true
        await #expect(throws: URLError(.networkConnectionLost)) {
            try await interrupted.resolve(.verify(code: code))
        }
        let original = try #require(await pair.server.state.epochs.first)
        let retry = try await pair.alice.resolve(.verify(code: code))
        guard case .awaitingConfirmation = retry.state.phase else { throw RestoreError.unexpected }
        #expect(await pair.server.state.epochs.count == 1)

        await pair.server.rewind(before)
        let restored = try await pair.alice.resolve()
        #expect(restored.state.phase == retry.state.phase)
        #expect(restored.session?.identity.epochID == nil)
        #expect(await pair.server.attempts == [.propose])
        let pending = try #require(await pair.server.state.epochs.first)
        #expect(pending.transcript == original.transcript)
        #expect(pending.signature == original.signature)
        #expect(pending.acceptedBy == nil && pending.acceptance == nil)
    }

    @Test(arguments: [true, false])
    func eitherPhoneCanRestoreBothUnacceptedPredecessors(aliceRotates: Bool) async throws {
        let pair = try await RestorePair()
        let before = await pair.server.state
        let rotating = aliceRotates ? pair.alice : pair.bob
        _ = try await pair.alice.resolve(.verify(code: pair.bob.displayedCode()))
        _ = try await rotating.resolve(.rotate)
        _ = try await pair.bob.resolve(.verify(code: pair.alice.displayedCode()))
        _ = try await rotating.resolve(.rotate)
        let agreed = try await pair.confirm()
        let original = await pair.server.state.epochs
        try #require(original.count == 3)
        try #require(original.prefix(2).allSatisfy { $0.acceptedBy == nil && $0.endedAt != nil })

        await pair.server.rewind(before)
        guard case .repair(let offer) = try await rotating.resolve().state.phase else {
            throw RestoreError.unexpected
        }
        let repaired = try await rotating.resolve(.repair(offer))
        #expect(repaired.state.phase == .ready)
        #expect(await pair.server.attempts == [.restoreArchives, .restore])
        let restored = await pair.server.state.epochs
        #expect(restored.map(\.transcript) == original.map(\.transcript))
        #expect(restored.map(\.signature) == original.map(\.signature))
        #expect(restored.map(\.acceptance) == original.map(\.acceptance))
        #expect(restored.prefix(2).allSatisfy { $0.acceptedBy == nil && $0.endedAt != nil })
        #expect(try await pair.alice.ready().epochs == agreed.alice.epochs)
        #expect(try await pair.bob.ready().epochs == agreed.bob.epochs)
    }

    @Test func anApprovedPhoneCanRestoreAProposalItOnlySawAfterItEnded() async throws {
        let pair = try await RestorePair()
        let before = await pair.server.state
        _ = try await pair.alice.resolve(.verify(code: pair.bob.displayedCode()))
        let proposal = try #require(await pair.server.state.epochs.first)
        _ = try await pair.bob.resolve(.rotate)
        let current = try await pair.confirm().bob

        let next = try await pair.bob.approveAnotherPhone()
        let enrolled = try await next.phone.ready()
        try #require(enrolled.epochs == current.epochs && enrolled.identity.deviceID != current.identity.deviceID)

        await pair.server.rewind(before)
        let repaired = try await next.resolve()
        #expect(repaired.state.phase == .ready)
        #expect(repaired.session?.identity == enrolled.identity)
        #expect(repaired.session?.epochs == current.epochs)
        let prior = try #require(await pair.server.state.epochs.first)
        #expect(prior.transcript == proposal.transcript)
        #expect(prior.signature == proposal.signature)
        #expect(prior.endedAt != nil && prior.acceptedBy == nil)
    }

    @Test(arguments: [true, false], [true, false])
    func aLateProposalReceiptRepairsTheOriginalPairWithoutRotation(
        enableCloudBeforeCheck: Bool, missingOnlyOneChunk: Bool
    ) async throws {
        let pair = try await RestorePair()
        let before = await pair.server.state
        _ = try await pair.alice.resolve(.verify(code: pair.bob.displayedCode()))
        let proposal = try #require(await pair.server.state.epochs.first)
        let newer = try #require(try await pair.bob.resolve(.rotate).session)
        let consent = EncryptionAction.enableCloudRecovery(device: newer.identity.deviceID)
        if enableCloudBeforeCheck { _ = try await pair.bob.resolve(consent) }
        let agreed = try await pair.confirm().bob
        if !enableCloudBeforeCheck { _ = try await pair.bob.resolve(consent) }

        let phone = RestorePhone(user: pair.bob.user, peer: pair.alice.user, server: pair.server)
        let next = ApprovingPhone(phone: phone, board: ApprovalBoard(server: pair.server))
        let delayed = "receipt.proposal." + proposal.transcript.transcriptHash + (missingOnlyOneChunk ? ".0" : "")
        var missing: [String: Data] = [:]
        for name in try pair.bob.storage.names(synchronized: true) {
            let data = try #require(try pair.bob.storage.read(name, synchronized: true))
            if name.hasPrefix(delayed) {
                missing[name] = data
            } else {
                try phone.storage.insert(data, name: name, synchronized: true)
            }
        }
        try #require(!missing.isEmpty)
        await pair.server.rewind(before)
        let waiting = try await next.resolve()
        #expect(waiting.state.phase == .recheckRelationship)
        #expect(waiting.session?.archiveID == agreed.archiveID)
        #expect(waiting.session?.identity.epochID == nil)
        #expect(await pair.server.state.epochs.isEmpty)

        for (name, data) in missing { try phone.storage.insert(data, name: name, synchronized: true) }
        let restored = try await phone.ready()
        #expect(restored.archiveID == agreed.archiveID)
        #expect(restored.identity.epochID == agreed.identity.epochID)
        #expect(restored.epochs == agreed.epochs)
        #expect(await pair.server.attempts == [.restore])
        #expect(await pair.server.state.epochs.first?.signature == proposal.signature)
    }

    @Test func aMissingPartnerRotationAllowsAFreshCheckWithoutTrustingTheOlderKey() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let before = await pair.server.state
        let oldCode = try before.directory(for: pair.alice).activePair().code(from: pair.bob.user)
        _ = try await pair.alice.resolve(.rotate)
        _ = try await pair.bob.resolve(.rotate)
        let current = try await pair.confirm()
        let pin = try pair.alice.pairPin()

        await pair.server.rewind(before)
        try await pair.alice.requireRecheck()
        await #expect(throws: ContentProtectionError.revoked) {
            try await pair.alice.resolve(.verify(code: oldCode))
        }
        #expect(await pair.server.attempts == [.replace])
        #expect(try pair.alice.pairPin() == pin)
        let renewed = try await pair.alice.resolve(.rotate)
        guard case .verify = renewed.state.phase else { throw RestoreError.unexpected }
        #expect(renewed.session?.identity.epochID == nil)
        #expect(renewed.session?.archives[current.alice.archiveID] == current.alice.archiveKey)
        #expect(try pair.alice.pairPin() == pin)
        #expect(await pair.server.attempts == [.replace, .replace])
    }

    @Test func competingUnacceptedProposalsRequireAnExplicitFreshCheck() async throws {
        let pair = try await RestorePair()
        let before = await pair.server.state
        let aliceCode = try await pair.alice.displayedCode()
        let bobCode = try await pair.bob.displayedCode()
        _ = try await pair.alice.resolve(.verify(code: bobCode))
        let original = try pair.alice.pairPin()
        await pair.server.rewind(before)
        _ = try await pair.bob.resolve(.verify(code: aliceCode))
        let competing = try #require(await pair.server.state.epochs.first)
        try #require(competing.id != original.epoch && competing.generation == original.epochNumber)

        try await pair.alice.requireRecheck()
        await #expect(throws: ContentProtectionError.revoked) {
            try await pair.alice.resolve(.verify(code: bobCode))
        }
        #expect(try pair.alice.pairPin() == original)
        #expect(await pair.server.attempts == [.propose])
        let renewed = try await pair.alice.resolve(.rotate)
        guard case .verify(let code) = renewed.state.phase else { throw RestoreError.unexpected }
        #expect(code != aliceCode)
        #expect(renewed.session?.identity.epochID == nil)
        #expect(try pair.alice.pairPin() == original)
        #expect(try await pair.bob.displayedCode() == bobCode)
        let checked = try await pair.confirm()
        #expect(checked.alice.epochs == checked.bob.epochs)
        #expect(checked.alice.epochs.count == 1)
        #expect(checked.alice.identity.epochID != original.epoch)
        #expect(checked.alice.identity.epochID != competing.id)
        #expect(await pair.server.state.epochs.first?.acceptedBy == nil)
        #expect(await pair.server.attempts == [.propose, .replace, .propose, .accept])
    }

    @Test func anAcceptedForkWithValidSignaturesCannotReplaceAnExistingAgreement() async throws {
        let pair = try await RestorePair()
        let alice = try await pair.alice.approveAnotherPhone().phone
        let bob = try await pair.bob.approveAnotherPhone().phone
        let before = await pair.server.state
        let original = try await pair.confirm()
        let pin = try pair.alice.pairPin()
        let agreed = await pair.server.state

        await pair.server.rewind(before)
        let aliceCode = try await alice.displayedCode()
        let bobCode = try await bob.displayedCode()
        _ = try await bob.resolve(.verify(code: aliceCode))
        _ = try await alice.resolve(.verify(code: bobCode))
        let fork = try await bob.ready()
        try #require(fork.identity.epochID != pin.epoch)
        try #require(fork.archiveID == original.bob.archiveID)
        try #require(try await alice.ready().archiveID == original.alice.archiveID)

        try await pair.alice.requireRecheck()
        await #expect(throws: ContentProtectionError.revoked) {
            try await pair.alice.resolve(.verify(code: bobCode))
        }
        #expect(await pair.server.attempts == [.propose, .accept])
        #expect(try pair.alice.pairPin() == pin)
        await pair.server.rewind(agreed)
        #expect(try await pair.alice.ready().epochs == original.alice.epochs)
        #expect(await pair.server.attempts.isEmpty)
    }

    @Test func aForkOfTheOwnerAccountCannotBeUsedToRenewAPair() async throws {
        let pair = try await RestorePair()
        let before = await pair.server.state
        _ = try await pair.alice.resolve(.rotate)
        _ = try await pair.confirm()
        let pin = try pair.alice.pairPin()
        await pair.server.rewind(before)
        let other = RestorePhone(user: pair.alice.user, peer: pair.bob.user, server: pair.server)
        _ = try await other.resolve(.startOver)
        await #expect(throws: ContentProtectionError.revoked) { try await pair.alice.resolve() }
        await #expect(throws: ContentProtectionError.revoked) { try await pair.alice.resolve(.rotate) }
        #expect(try pair.alice.pairPin() == pin)
        #expect(await pair.server.attempts == [.replace])
    }
}

private extension RestorePhone {
    func displayedCode() async throws -> String {
        guard case .verify(let code) = try await resolve().state.phase else { throw RestoreError.unexpected }
        return code
    }

    func pairPin() throws -> EncryptionPin {
        let pins = try EncryptionVault(user: user, storage: storage).pins()
        let couple = try #require(pins.compactMap(\.couple).first)
        return try #require(try EncryptionPin.highest(pins, for: couple))
    }

    func requireRecheck() async throws {
        let resolution = try await resolve()
        #expect(resolution.state.phase == .recheckRelationship)
        #expect(resolution.state.checkedPair == nil)
        #expect(resolution.verifiedDirectory == nil)
        let personal = try #require(resolution.session)
        #expect(personal.identity.userID == user)
        #expect(personal.identity.coupleID == nil && personal.identity.partnerID == nil)
        #expect(personal.identity.epochID == nil && personal.epochs.isEmpty)
        #expect(try await directory().account.current()?.archiveID == personal.archiveID)
    }

    func approveAnotherPhone() async throws -> ApprovingPhone {
        let owner = ApprovingPhone(phone: self, board: ApprovalBoard(server: server))
        let phone = RestorePhone(user: user, peer: peer, server: server)
        let next = ApprovingPhone(phone: phone, board: owner.board)
        let client = next.coordinator()
        guard case .request(let code, _, .personal) = try await client.resolve(.request(.personal)).state.phase else {
            throw RestoreError.unexpected
        }
        let request = try #require(try await owner.resolve().state.requests.first)
        _ = try await owner.resolve(.approve(request: request.id, code: code))
        _ = try await client.resolve()
        return next
    }
}
