import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionRestoreTests {
    @Test func aLostDevicesSignInMustEndBeforeRemovalCanSucceed() async throws {
        let pair = try await RestorePair()
        let phone = pair.alice
        let old = try await pair.confirm().alice
        let vault = EncryptionVault(user: phone.user, storage: phone.storage)
        let control = EncryptionCoordinator(vault: vault, remote: phone) {
            throw RestoreError.unexpected
        }
        _ = try await control.resolve(.refresh)
        await #expect(throws: RestoreError.self) { try await control.resolve(.rotate) }
        #expect(try await phone.ready().archiveID == old.archiveID)
        let rotated = try await phone.resolve(.rotate)
        #expect(rotated.session?.archiveID != old.archiveID)
    }

    @Test func aLateCloudKeyIsOfferedWithoutSilentlyReadingOrDiscardingEitherArchive() async throws {
        let pair = try await RestorePair()
        let old = try await pair.confirm().alice
        let draft = try note(from: old, text: "before reset")
        let new = RestorePhone(user: pair.alice.user, peer: pair.bob.user, server: pair.server)
        let reset = try await new.resolve(.startOver)
        #expect(reset.state.earlierKey == nil)
        let current = try #require(reset.session)
        #expect(current.archives[old.archiveID] == nil)
        let cloud = pair.alice.storage
        for name in try cloud.names(synchronized: true) {
            if let data = try cloud.read(name, synchronized: true) {
                try new.storage.insert(data, name: name, synchronized: true)
            }
        }
        let arrived = try await new.resolve()
        let offer = try #require(arrived.state.earlierKey)
        #expect(offer.method == .combine)
        #expect(arrived.session?.archives[old.archiveID] == nil)
        let restored = try await new.resolve(.recoverEarlier(offer))
        let keys = try #require(restored.session)
        #expect(keys.signingKey.publicKey.rawRepresentation != current.signingKey.publicKey.rawRepresentation)
        #expect(keys.archives[current.archiveID] == current.archiveKey)
        #expect(keys.archives[old.archiveID] == old.archiveKey)
        #expect(restored.state.earlierKey == nil)
        #expect(keys.identity.coupleID == nil)
        #expect(try draft.openForExport(using: keys, requester: old.identity.userID) == Data("before reset".utf8))
        await #expect(throws: (any Error).self) { try await new.resolve(.recoverEarlier(offer)) }
        #expect(try await new.resolve().session?.archiveID == keys.archiveID)
    }

    @Test func replacingAnAccountInAnotherLoginNeedsAnExplicitDecisionOnTheDisplacedPhone() async throws {
        let pair = try await RestorePair()
        let old = try await pair.confirm().alice
        let new = RestorePhone(user: pair.alice.user, peer: pair.bob.user, server: pair.server)
        let replacement = try #require(try await new.resolve(.startOver).session)
        let displaced = try await pair.alice.resolve()
        #expect(displaced.session == nil)
        #expect(displaced.state.keyWasReplaced)
        let choice = try #require(displaced.state.earlierKey)
        #expect(choice.method == .replace)
        let result = try await pair.alice.resolve(.recoverEarlier(choice))
        let recovered = try #require(result.session)
        #expect(recovered.archives[old.archiveID] == old.archiveKey)
        #expect(recovered.archives[replacement.archiveID] == nil)
        #expect(recovered.identity.epochID == nil)
        #expect(result.state.checkedPair == nil)
        await #expect(throws: (any Error).self) { try await pair.alice.resolve(.recoverEarlier(choice)) }
    }

    @Test func aRemovedDeviceCannotClaimTheNewKeyEvenIfTheDirectorySaysItWasAReset() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        let lost = RestorePhone(user: pair.alice.user, peer: pair.bob.user, server: pair.server)
        for name in try pair.alice.storage.names(synchronized: true) {
            let data = try #require(try pair.alice.storage.read(name, synchronized: true))
            try lost.storage.insert(data, name: name, synchronized: true)
        }
        let rotated = try await pair.alice.resolve(.rotate)
        let actual = try await lost.resolve()
        #expect(actual.state.keyWasReplaced)
        #expect(actual.state.earlierKey == nil)
        #expect(actual.session == nil)
        var snapshot = await pair.server.state
        let owner = try #require(snapshot.people[lost.user])
        let proof = try #require(owner.installation)
        snapshot.people[lost.user] = EncryptionPerson(
            userID: owner.userID, accounts: owner.accounts, devices: owner.devices,
            installation: VaultInstallation(kind: "abandon", deviceID: proof.deviceID, proof: proof.proof)
        )
        await pair.server.rewind(snapshot)
        let forged = try? await lost.resolve()
        #expect(forged?.state.earlierKey == nil)
        #expect(forged?.session == nil)
        #expect(try await pair.server.state.people[lost.user]?.current()?.archiveID == rotated.session?.archiveID)
        #expect(await pair.server.attempts.isEmpty)
    }

    @Test func theReadyScreenChecksBothDirectionsAndExplainsWhichKeyChanged() async throws {
        let pair = try await RestorePair()
        let initial = try await pair.alice.resolve().state
        #expect(initial.change == nil)
        #expect(initial.checkedPair == nil)
        _ = try await pair.confirm()
        let mine = try #require(try await pair.alice.resolve().state.checkedPair)
        let theirs = try #require(try await pair.bob.resolve().state.checkedPair)
        #expect(mine.matches(theirs.display))
        #expect(theirs.matches(mine.display))
        #expect(!mine.matches(mine.display))
        #expect(!mine.matches(""))
        let rotation = try await pair.alice.resolve(.rotate).state
        #expect(rotation.checkedPair == nil)
        #expect(rotation.change == .own)
        let partner = try await pair.bob.resolve().state
        #expect(partner.checkedPair == nil)
        #expect(partner.change == .partner)
        _ = try await pair.confirmRotation(by: pair.alice)
        let ready = try await pair.alice.resolve().state
        #expect(ready.change == .own)
        let rechecked = try #require(ready.checkedPair)
        #expect(rechecked.method == .continuity)
        #expect(rechecked.matches(theirs.display))
        #expect(rechecked.display != mine.display)
        let other = try await pair.bob.resolve().state
        #expect(other.checkedPair?.method == nil)
        #expect(rechecked.matches(other.checkedPair?.display ?? ""))
        #expect(other.change == .partner)
    }

    @Test func onePhoneRestoresTheSameRotationAndMutuallySignedEpoch() async throws {
        let pair = try await RestorePair()
        let first = try await pair.confirm()
        let older = try note(from: first.alice, text: "before rotation")
        let previous = await pair.server.state
        _ = try await pair.alice.resolve(.rotate)
        let current = try await pair.confirmRotation(by: pair.alice)
        let recent = try note(from: current.bob, text: "after rotation")
        let signed = try #require(await pair.server.rotation)
        let epoch = try #require(await pair.server.state.epochs.last)
        #expect(first.alice.archiveID != current.alice.archiveID)
        #expect(first.alice.identity.epochID != current.alice.identity.epochID)
        #expect(throws: (any Error).self) { try recent.open(using: first.alice) }

        await pair.server.rewind(previous)
        let alice = try await pair.alice.ready()
        #expect(await pair.server.attempts == [.replace, .restore])
        let replay = try #require(await pair.server.rotation)
        #expect(replay.account == signed.account)
        #expect(replay.device == signed.device)
        #expect(replay.proof == signed.proof)
        #expect(replay.authorization.deviceID == signed.authorization.deviceID)
        #expect(replay.authorization.signature == signed.authorization.signature)
        let restored = try #require(await pair.server.receipt)
        try checkReceipt(restored, for: epoch, by: current.alice)
        let bob = try await pair.bob.ready()
        #expect(await pair.server.attempts == [.replace, .restore])
        #expect(alice.identity == current.alice.identity)
        #expect(bob.identity == current.bob.identity)
        #expect(alice.epochs == current.alice.epochs)
        #expect(bob.epochs == current.bob.epochs)
        #expect(try older.open(using: bob) == Data("before rotation".utf8))
        #expect(try recent.open(using: alice) == Data("after rotation".utf8))
        #expect(try note(from: alice, text: "new").open(using: bob) == Data("new".utf8))
    }

    private func checkReceipt(
        _ receipt: EpochRestoration, for epoch: RelationshipEpoch, by session: EncryptionSession
    ) throws {
        #expect(receipt.epoch.transcript == epoch.transcript)
        #expect(receipt.epoch.signature == epoch.signature)
        #expect(receipt.epoch.acceptedBy == nil)
        #expect(receipt.epoch.acceptance == nil)
        #expect(receipt.epoch.endedAt == nil)
        #expect(receipt.acceptedBy == epoch.acceptedBy)
        #expect(receipt.acceptance == epoch.acceptance)
        #expect(receipt.deviceID == session.identity.deviceID)
        let message = [
            "restore1", epoch.transcript.transcriptHash, receipt.acceptedBy.encryptionID,
            receipt.acceptance.base64EncodedString(), receipt.deviceID.encryptionID
        ].joined(separator: ".")
        try message.verify(signature: receipt.proof, key: session.signingKey.publicKey)
    }

    private func note(from session: EncryptionSession, text: String) throws -> ContentCipher {
        let binding = ContentBinding("note", object: UUID().encryptionID, revision: UUID().encryptionID)
        let header = try SealedContentHeader(identity: session.identity, archive: session.archiveID, binding: binding)
        return try ContentCipher(ContentCipher.seal(Data(text.utf8), header: header, using: session))
    }
}

extension EncryptionRestoreTests {
    @Test func damagedReceiptCannotAuthorizeRecoveryOrFallBackToAProposal() async throws {
        let pair = try await RestorePair()
        let previous = await pair.server.state
        _ = try await pair.confirm()
        let epoch = try #require(await pair.server.state.epochs.first)
        let key = "receipt.accepted." + epoch.transcript.transcriptHash + ".0"
        for sync in [true, false] {
            var chunk = try #require(try pair.alice.storage.read(key, synchronized: sync))
            try #require(!chunk.isEmpty)
            chunk[chunk.startIndex] ^= 1
            try pair.alice.storage.insert(chunk, name: key, synchronized: sync)
        }
        await pair.server.rewind(previous)
        try await pair.alice.requireNoRepair()
    }

    enum Damage: CaseIterable, Sendable { case proposal, acceptance, partialAcceptance, ended }

    @Test(arguments: Damage.allCases)
    func damagedOrRetiredEpochsCannotBeRepaired(damage: Damage) async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        var previous = await pair.server.state
        let invalid = Data(repeating: 9, count: 64)
        switch damage {
        case .proposal:
            previous.epochs[0].acceptedBy = nil
            previous.epochs[0].acceptance = nil
            previous.epochs[0].signature = invalid
        case .acceptance:
            previous.epochs[0].acceptance = invalid
        case .partialAcceptance:
            previous.epochs[0].acceptedBy = nil
            previous.epochs[0].acceptance = invalid
        case .ended:
            previous.epochs[0].endedAt = "2026-12-14T01:00:00.000Z"
        }
        await pair.server.rewind(previous)
        try await pair.alice.requireNoRepair()
    }

    @Test(arguments: [false, true])
    func aRotationRequiresAnExactPrefixAndANonrevokedAuthor(revoked: Bool) async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        var previous = await pair.server.state
        _ = try await pair.alice.resolve(.rotate)
        _ = try await pair.confirmRotation(by: pair.alice)
        let owner = pair.alice.user
        let profile = try #require(previous.people[owner])
        if revoked {
            var devices = profile.devices
            devices[0].revokedAt = "2026-12-14T01:00:00.000Z"
            previous.people[owner] = EncryptionPerson(
                userID: owner, accounts: profile.accounts, devices: devices, installation: profile.installation
            )
        } else {
            let branch = try VaultCreation(
                archive: PersonalArchive.fresh(userID: owner),
                installation: InstallationKeys(), secret: SymmetricKey(size: .bits256)
            )
            previous.people[owner] = EncryptionPerson(
                userID: owner, accounts: [branch.account], devices: [branch.device],
                installation: VaultInstallation(kind: "create", deviceID: branch.device.id, proof: branch.proof)
            )
        }
        await pair.server.rewind(previous)
        try await pair.alice.requireNoRepair()
    }
}

private extension RestorePhone {
    func requireNoRepair() async throws {
        do {
            let resolution = try await resolve()
            #expect(resolution.session?.identity.epochID == nil)
            #expect(resolution.session?.epochs.isEmpty != false)
        } catch is ContentProtectionError {
            // Refusing the entire directory also leaves no pair session.
        }
        #expect(await server.attempts.isEmpty)
    }
}

extension EncryptionRestoreTests {
    @Test func recipientCanRestoreOnlyTheExactMissingAcceptance() async throws {
        let pair = try await RestorePair()
        let current = try await pair.confirm()
        var pending = await pair.server.state
        let epoch = try #require(pending.epochs.first)
        pending.epochs[0].acceptedBy = nil
        pending.epochs[0].acceptance = nil
        await pair.server.rewind(pending)
        let session = try await pair.bob.ready()
        #expect(session.epochs == current.bob.epochs)
        #expect(await pair.server.attempts == [.restore])
        let receipt = try #require(await pair.server.receipt)
        try checkReceipt(receipt, for: epoch, by: current.bob)
    }

    @Test func anUnconfirmedProposalNeverRestoresAnApproval() async throws {
        let pair = try await RestorePair()
        let original = await pair.server.state
        guard case .verify(let code) = try await pair.bob.resolve().state.phase else { throw RestoreError.unexpected }
        _ = try await pair.alice.resolve(.verify(code: code))
        let pending = try #require(await pair.server.state.epochs.first)
        await pair.server.rewind(original)
        let result = try await pair.alice.resolve()
        guard case .awaitingConfirmation = result.state.phase else { throw RestoreError.unexpected }
        #expect(result.session?.identity.epochID == nil)
        #expect(await pair.server.attempts == [.propose])
        let restored = try #require(await pair.server.state.epochs.first)
        #expect(restored.transcript == pending.transcript)
        #expect(restored.signature == pending.signature)
        #expect(restored.acceptance == nil && restored.acceptedBy == nil)
    }

    @Test func leavingRetiresTheReceiptEvenIfTheServerReplaysTheOldMembership() async throws {
        let pair = try await RestorePair()
        _ = try await pair.confirm()
        var original = await pair.server.state
        var separated = original
        separated.couple = nil
        await pair.server.rewind(separated)
        let personal = try #require(try await pair.bob.resolve().session)
        #expect(personal.identity.coupleID == nil && personal.epochs.isEmpty)
        #expect(await pair.server.attempts.isEmpty)
        original.epochs.removeAll()
        await pair.server.rewind(original)
        try await pair.bob.requireNoRepair()
    }

    @Test func aDifferentValidProposalCannotBeOverwrittenByALocalReceipt() async throws {
        let pair = try await RestorePair()
        var previous = await pair.server.state
        let approved = try await pair.confirm()
        let concurrent = try previous.directory(for: pair.alice).activePair()
        let owner = concurrent.own
        let vault = EncryptionVault(user: owner.userID, storage: pair.alice.storage)
        let secret = try #require(try vault.secret(for: owner.archiveID, synchronized: false))
        let alternate = try RelationshipEpoch.propose(
            concurrent, code: concurrent.code(from: pair.bob.user),
            archive: PersonalArchive.recover(owner, userID: owner.userID, secret: secret),
            installation: #require(try vault.installation(for: owner.archiveID))
        )
        #expect(alternate.id != approved.alice.identity.epochID)
        previous.epochs = [alternate]
        await pair.server.rewind(previous)
        try await pair.bob.requireNoRepair()
    }
}
