import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct EncryptionRoutineContinuityTests {
    @Test(arguments: [true, false])
    func onlyThePartnerChecksTheNewCodeAfterRemovingOtherDevices(creatorRotates: Bool) async throws {
        let pair = try await RestorePair()
        let original = try await pair.confirm()
        let owner = creatorRotates ? pair.alice : pair.bob
        let peer = creatorRotates ? pair.bob : pair.alice
        let old = creatorRotates ? original.alice : original.bob
        let oldCode = try await owner.directory().activePair().code(from: owner.user)
        let previous = try note("before", from: old)
        let rotation = try await owner.resolve(.rotate)
        guard case .awaitingConfirmation(let code) = rotation.state.phase else {
            Issue.record("The original signer should propose without entering the unchanged partner code.")
            return
        }
        #expect(code != oldCode)
        #expect(rotation.state.automaticCheck == .continuity)
        let personal = try #require(rotation.session)
        #expect(rotation.state.rotationRecovery == .offer(personal.identity.deviceID))
        #expect(personal.identity.deviceID != old.identity.deviceID)
        #expect(personal.identity.epochID == nil && personal.epochs.isEmpty)
        let pending = try #require(try await owner.directory().activePair().active)
        #expect(pending.id != old.identity.epochID && pending.acceptedBy == nil)
        #expect(pending.senderDeviceID == personal.identity.deviceID)

        // A new coordinator reads the pending proposal without the partner online.
        let waiting = try await owner.resolve()
        #expect(waiting.state.phase == rotation.state.phase)
        #expect(waiting.state.automaticCheck == .continuity)
        #expect(waiting.session?.identity.epochID == nil)
        try requireManual(await peer.resolve())
        await #expect(throws: ContentProtectionError.unverified) { try await peer.resolve(.verify(code: oldCode)) }
        #expect(await pair.server.state.epochs.last?.acceptedBy == nil)
        #expect(try await owner.resolve().state.automaticCheck == .continuity)
        let confirmed = try await peer.resolve(.verify(code: code))
        let accepted = try await owner.resolve()
        #expect(confirmed.state.phase == .ready && confirmed.state.automaticCheck == nil)
        #expect(accepted.state.phase == .ready && accepted.state.automaticCheck == nil)
        let recipient = try #require(confirmed.session)
        let sender = try #require(accepted.session)
        #expect(recipient.identity.epochID == pending.id)
        #expect(sender.identity.epochID == pending.id)
        #expect(await pair.server.state.epochs.count == 2)
        try checkMessages(sender: sender, recipient: recipient, old: old, previous: previous)
    }

    private func checkMessages(
        sender: EncryptionSession, recipient: EncryptionSession, old: EncryptionSession, previous: ContentCipher
    ) throws {
        #expect(recipient.signers[old.identity.deviceID]?.retired == true)
        #expect(try previous.open(using: recipient) == Data("before".utf8))
        let fresh = try note("after", from: sender)
        #expect(try fresh.open(using: recipient) == Data("after".utf8))
        let reply = try note("reply", from: recipient)
        #expect(try reply.open(using: sender) == Data("reply".utf8))
        #expect(throws: ContentProtectionError.missingKey) { try reply.open(using: old) }
    }

    @Test func signingBackInOnTheSameInstallationReopensThePinnedAgreementWithoutCodes() async throws {
        let pair = try await RestorePair()
        let original = try await pair.confirm()
        let phone = PaeoniaEncryption.inMemory()
        phone.install(original.alice)
        let sender = PaeoniaEncryption.inMemory()
        sender.install(original.bob)
        let binding = ContentBinding("note", object: UUID().encryptionID, revision: UUID().encryptionID)
        let note = try sender.sealText("welcome back", for: binding)
        try phone.purge()
        #expect(throws: ContentProtectionError.locked) { try phone.openText(note, for: binding) }
        let returning = try await pair.alice.ready()
        #expect(returning.identity == original.alice.identity)
        phone.install(returning)
        #expect(try phone.openText(note, for: binding) == "welcome back")
    }

    enum MissingEvidence: CaseIterable, Sendable { case pin, acceptedReceipt, localPin }

    @Test(arguments: MissingEvidence.allCases)
    func aDirectoryAgreementAloneCannotReplaceLocalEvidence(missing: MissingEvidence) async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let owner = pair.alice
        let prior = try await owner.directory().activePair()
        let pin = EncryptionPin(owner: prior.own, pair: prior)
        let copy = RestorePhone(user: owner.user, peer: owner.peer, server: pair.server)
        for sync in [false, true] {
            for name in try owner.storage.names(synchronized: sync) {
                if name == pin.itemName && (missing == .pin || (missing == .localPin && !sync)) { continue }
                if name.hasPrefix("receipt.accepted.") && missing == .acceptedReceipt { continue }
                let value = try #require(try owner.storage.read(name, synchronized: sync))
                try copy.storage.insert(value, name: name, synchronized: sync)
            }
        }
        try requireManual(await copy.resolve(.rotate))
        try requireManual(await copy.resolve())
        #expect(await pair.server.state.epochs.count == 1)
    }

    enum InvalidAgreement: CaseIterable, Sendable { case changedAcceptance, revokedPartner }

    @Test(arguments: InvalidAgreement.allCases)
    func aMatchingProposalHashIsInsufficientWithoutBothTrustedSigners(change: InvalidAgreement) async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        var changed = await pair.server.state
        switch change {
        case .changedAcceptance:
            changed.epochs[0].acceptance = Data(repeating: 9, count: 64)
        case .revokedPartner:
            let peer = try #require(changed.people[pair.bob.user])
            var devices = peer.devices
            devices[0].revokedAt = Date().ISO8601Format()
            changed.people[peer.userID] = EncryptionPerson(
                userID: peer.userID, accounts: peer.accounts, devices: devices, installation: peer.installation
            )
        }
        await pair.server.rewind(changed)
        do {
            try requireManual(await pair.alice.resolve(.rotate))
        } catch let error as ContentProtectionError {
            #expect(error == .invalidSignature || error == .revoked)
        }
        #expect(await pair.server.state.epochs.count == 1)
    }

    @Test(arguments: [true, false])
    func crossingOrRepeatingRotationsWithoutAnAcceptanceNeedsCodes(sameOwner: Bool) async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        _ = try await pair.alice.resolve(.rotate)
        let second = sameOwner ? pair.alice : pair.bob
        try requireManual(await second.resolve(.rotate))
        try requireManual(await pair.alice.resolve())
        try requireManual(await pair.bob.resolve())
        let directory = try await pair.alice.directory().activePair()
        #expect(directory.active == nil)
    }

    @Test func aSeparationTombstonePreventsAnAutomaticProposalAfterMembershipReplay() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let together = await pair.server.state
        var apart = together
        apart.couple = nil
        await pair.server.rewind(apart)
        let separated = try await pair.bob.resolve()
        #expect(separated.session?.identity.coupleID == nil)

        await pair.server.rewind(together)
        try requireManual(await pair.bob.resolve(.rotate))
        try requireManual(await pair.alice.resolve())
        #expect(await pair.server.state.epochs.count == 1)
    }

    @Test func anOlderSignedAgreementCannotReplaceTheLastCheckedPartnerWhenRotating() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let original = await pair.server.state
        let replacement = RestorePhone(user: pair.bob.user, peer: pair.alice.user, server: pair.server)
        guard case .verify(let newCode) = try await replacement.resolve(.startOver).state.phase,
              case .verify(let mine) = try await pair.alice.resolve().state.phase else {
            throw RestoreError.unexpected
        }
        _ = try await replacement.resolve(.verify(code: mine))
        let newer = try await pair.alice.resolve(.verify(code: newCode))
        try #require(newer.state.phase == .ready)

        await pair.server.rewind(original)
        try requireManual(await pair.alice.resolve(.rotate))
        try requireManual(await pair.alice.resolve())
        #expect(await pair.server.state.epochs.count == 1)
    }

    @Test func aRestoredAccountSecretAloneNeedsACodeToTrustAnUnpinnedAgreement() async throws {
        let pair = try await RestorePair()
        let original = try await pair.confirm()
        let peer = pair.bob
        let fresh = ApprovingPhone(
            phone: RestorePhone(user: peer.user, peer: peer.peer, server: pair.server),
            board: ApprovalBoard(server: pair.server)
        )
        let vault = EncryptionVault(user: peer.user, storage: peer.storage)
        let id = original.bob.archiveID
        let secret = try #require(try vault.secret(for: id, synchronized: true))
        try fresh.vault.save(secret, for: id, synchronized: true)
        let restored = try await fresh.resolve()
        try requireManual(restored)
        #expect(restored.session?.archiveKey == original.bob.archiveKey)
        let code = try #require(try await pair.alice.resolve().state.checkedPair).display
        let checked = try await fresh.resolve(.verify(code: code))
        #expect(checked.state.phase == .ready)
        #expect(checked.session?.identity.epochID == original.bob.identity.epochID)
    }

    @Test func iCloudReenrollmentOpensTheSameAgreementButCannotRotateForTheOriginalSigner() async throws {
        let pair = try await RestorePair()
        let original = try await pair.confirm()
        let fresh = ApprovingPhone(
            phone: RestorePhone(user: pair.alice.user, peer: pair.bob.user, server: pair.server),
            board: ApprovalBoard(server: pair.server)
        )
        try deliverKeychain(from: pair.alice, to: fresh.phone)
        let enrolled = try await fresh.resolve()
        #expect(enrolled.state.phase == .ready)
        let joined = try #require(enrolled.session)
        try #require(joined.identity.epochID == original.alice.identity.epochID)
        try #require(joined.identity.deviceID != original.alice.identity.deviceID)
        let message = try note("recovered", from: original.bob)
        #expect(try message.open(using: joined) == Data("recovered".utf8))
        try requireManual(await fresh.resolve(.rotate))
        try requireManual(await pair.bob.resolve())
        #expect(await pair.server.state.epochs.count == 1)
    }

    @Test(arguments: [true, false])
    func startingOverOrGettingReleasedHistoryStillNeedsACheckAfterALateRecovery(approved: Bool) async throws {
        let pair = try await RestorePair()
        let original = try await pair.confirm()
        let board = ApprovalBoard(server: pair.server)
        let replacement = RestorePhone(user: pair.bob.user, peer: pair.alice.user, server: pair.server)
        let phone = ApprovingPhone(phone: replacement, board: board).coordinator()
        if approved {
            let alice = ApprovingPhone(phone: pair.alice, board: board)
            let request = try await phone.resolve(.request(.released))
            guard case .request(let code, _, .released) = request.state.phase else { throw RestoreError.unexpected }
            let pending = try #require(try await alice.resolve().state.requests.first)
            _ = try await alice.resolve(.approve(request: pending.id, code: code))
            try requireManual(await phone.resolve())
        } else {
            try requireManual(await phone.resolve(.startOver))
        }
        try requireManual(await pair.alice.resolve())
        try deliverKeychain(from: pair.bob, to: replacement)
        let delayed = try await phone.resolve()
        try requireManual(delayed)
        let offer = try #require(delayed.state.earlierKey)
        let combined = try await phone.resolve(.recoverEarlier(offer))
        try requireManual(combined)
        #expect(combined.session?.archives[original.bob.archiveID] == original.bob.archiveKey)
        try requireManual(await pair.alice.resolve())
        #expect(await pair.server.state.epochs.count == 1)
    }

    private func requireManual(_ resolution: EncryptionResolution) throws {
        guard case .verify = resolution.state.phase else { throw RestoreError.unexpected }
        #expect(resolution.state.automaticCheck == nil)
        #expect(resolution.state.checkedPair == nil && resolution.verifiedDirectory == nil)
        let personal = try #require(resolution.session)
        #expect(personal.identity.epochID == nil && personal.epochs.isEmpty)
    }

    private func deliverKeychain(from old: RestorePhone, to next: RestorePhone) throws {
        for name in try old.storage.names(synchronized: true) {
            let value = try #require(try old.storage.read(name, synchronized: true))
            try next.storage.insert(value, name: name, synchronized: true)
        }
    }

    private func note(_ text: String, from session: EncryptionSession) throws -> ContentCipher {
        let binding = ContentBinding("note", object: UUID().encryptionID, revision: UUID().encryptionID)
        let header = try SealedContentHeader(identity: session.identity, archive: session.archiveID, binding: binding)
        return try ContentCipher(ContentCipher.seal(Data(text.utf8), header: header, using: session))
    }
}

extension EncryptionRoutineContinuityTests {
    @Test(arguments: [true, false], [true, false])
    func anInterruptedRotationCanResumeOnlyInAnUnbrokenRelationship(
        lostProposalReply: Bool, separated: Bool
    ) async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        var interrupted = pair.alice
        interrupted.losesReplacementReply = !lostProposalReply
        interrupted.losesProposalReply = lostProposalReply
        await #expect(throws: URLError(.networkConnectionLost)) { try await interrupted.resolve(.rotate) }
        let snapshot = await pair.server.state
        if separated {
            var apart = snapshot
            apart.couple = nil
            await pair.server.rewind(apart)
            let personal = try #require(try await pair.alice.resolve().session)
            #expect(personal.identity.coupleID == nil)
            await pair.server.rewind(snapshot)
            let replay = try await pair.alice.resolve()
            #expect(replay.state.automaticCheck == nil)
            #expect(await pair.server.state.epochs.count == snapshot.epochs.count)
            try requireManual(replay)
            return
        }
        let resumed = try await pair.alice.resolve()
        #expect(resumed.state.automaticCheck == .continuity)
        #expect(resumed.session?.identity.epochID == nil)
        let pending = try #require(try await pair.alice.directory().activePair().active)
        #expect(await pair.server.state.epochs.count == 2)
        if lostProposalReply {
            #expect(pending.transcript == snapshot.epochs.last?.transcript)
            #expect(pending.signature == snapshot.epochs.last?.signature)
        }
        try requireManual(await pair.bob.resolve())
    }
}
