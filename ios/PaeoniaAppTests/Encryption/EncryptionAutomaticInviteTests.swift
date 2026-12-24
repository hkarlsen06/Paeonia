import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionAutomaticInviteTests {
    struct Invitation {
        let phones: RestorePair
        let shared: EncryptionInvitationStore
        let received: EncryptionInvitationStore
        let token: PrivatePairingInvitation
        let route: PrivateInvitationRoute

        init(sharedOnThisPhone: Bool = true, savedByRecipient: Bool = true, wrongHash: Bool = false) async throws {
            let pair = try await RestorePair()
            let context = try await pair.alice.directory().activePair()
            let expiry = Date(timeIntervalSinceNow: 300)
            let owner = EncryptionInvitationStore((sharedOnThisPhone ? pair.alice.storage : LifecycleStore()))
            let incoming = EncryptionInvitationStore(pair.bob.storage)
            let token = try owner.share(
                id: UUID(), code: "0ABCDE", expiresAt: expiry,
                accountHash: wrongHash ? "wrong".transcriptHash : context.own.transcript.transcriptHash
            )
            let captured = try PrivatePairingInvitation(url: token.url)
            if savedByRecipient {
                let preview = EncryptionInvitationStore.Preview(
                    id: token.id, code: token.code, expiresAt: expiry, inviterID: pair.alice.user
                )
                try incoming.stage(captured, preview: preview, accountHash: context.peer.transcript.transcriptHash)
            }
            let route = PrivateInvitationRoute(
                id: token.id, inviterID: pair.alice.user, joinerID: pair.bob.user,
                expiresAt: expiry.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
            )
            var snapshot = await pair.server.state
            snapshot.privateInvite = route
            await pair.server.rewind(snapshot)
            phones = pair
            shared = owner
            received = incoming
            self.token = token
            self.route = route
        }
    }

    @Test(arguments: [true, false])
    func bothPhonesConfirmTheFirstConversationWithoutCodes(inviterOpensFirst: Bool) async throws {
        let setup = try await Invitation()
        let phones = setup.phones
        if inviterOpensFirst {
            let wait = try await phones.alice.resolve()
            #expect(wait.state.automaticCheck == .invitation)
            #expect(wait.session?.identity.epochID == nil)
            #expect(await phones.server.state.epochs.isEmpty)
        }
        let offered = try await phones.bob.resolve()
        guard case .awaitingConfirmation = offered.state.phase else { throw RestoreError.unexpected }
        #expect(offered.state.automaticCheck == .invitation)
        #expect(offered.session?.identity.epochID == nil)
        #expect(try await phones.bob.resolve().state.automaticCheck == .invitation)
        let accepting = try await phones.alice.resolve()
        #expect(accepting.state.phase == .ready)
        let accepted = try await phones.bob.resolve()
        #expect(accepted.state.phase == .ready)
        #expect(accepting.state.checkedPair?.method == .invitation)
        #expect(accepted.state.checkedPair?.method == .invitation)
        let first = try #require(accepting.session)
        let second = try #require(accepted.session)
        let epoch = try #require(first.identity.epochID)
        #expect(second.identity.epochID == epoch)
        #expect(try first.relationshipKey(for: epoch) == second.relationshipKey(for: epoch))
        #expect(await phones.server.attempts == [.propose, .accept])
        let signed = try #require(await phones.server.state.epochs.first)
        #expect(try !JSONEncoder().encode(signed).contains(Data("pi1.".utf8)))
        #expect(try setup.shared.claim(setup.token.id)?.id == epoch)
        #expect(try setup.received.claim(setup.token.id)?.id == epoch)
        for phone in [phones.alice, phones.bob] {
            let names = try phone.storage.names(synchronized: true)
            #expect(names.allSatisfy { !EncryptionInvitationStore.isCredential($0) })
        }
    }

    @Test func bothLostRepliesRecoverUsingTheExactSignedProposalAfterRelaunch() async throws {
        let setup = try await Invitation()
        let phones = setup.phones
        var joining = phones.bob
        joining.losesProposalReply = true
        await #expect(throws: URLError.self) { try await joining.resolve() }
        var inviting = phones.alice
        inviting.losesAcceptanceReply = true
        await #expect(throws: URLError.self) { try await inviting.resolve() }
        _ = try await phones.alice.ready()
        _ = try await phones.bob.ready()
        #expect(await phones.server.attempts == [.propose, .accept])
    }

    @Test func anIndependentCodeCheckAndAnAutomaticCheckRecordTheSamePin() async throws {
        let phones = try await Invitation().phones
        _ = try await phones.bob.resolve()
        _ = try await phones.alice.resolve()
        for phone in [phones.alice, phones.bob] {
            let pair = try await phone.directory().activePair()
            let pin = EncryptionPin(owner: pair.own, pair: pair)
            let vault = EncryptionVault(user: phone.user, storage: phone.storage)
            // A second installation may check manually while Keychain is catching up.
            // Its pin must be byte-identical, even when the local labels differ.
            try vault.record(pin, synchronize: true)
            #expect(try vault.pins().filter { $0.couple == pair.coupleID } == [pin])
            #expect(try await phone.resolve().state.checkedPair?.method == .invitation)
        }
    }

    @Test func aMissingOrChangedInvitationCannotAuthenticateFromDirectoryDataAlone() async throws {
        let missing = try await Invitation(sharedOnThisPhone: false)
        _ = try await missing.phones.bob.resolve()
        try requireCodes(await missing.phones.alice.resolve())
        let typed = try await Invitation(savedByRecipient: false)
        try requireCodes(await typed.phones.bob.resolve())
        let substituted = try await Invitation(wrongHash: true)
        try requireCodes(await substituted.phones.bob.resolve())
        try requireCodes(await substituted.phones.alice.resolve())
        #expect(await substituted.phones.server.attempts.isEmpty)
    }

    @Test func aValidProposalSignedWithoutThePrivateInviteNeedsAComparison() async throws {
        let setup = try await Invitation()
        let phones = setup.phones
        let pair = try await phones.bob.directory().activePair()
        _ = try await phones.bob.resolve(.verify(code: pair.code(from: pair.peer.userID)))
        try requireCodes(await phones.alice.resolve())
        #expect(await phones.server.state.epochs.first?.acceptedBy == nil)
    }

    @Test func aCredentialCannotAuthorizeADifferentPublicInvitation() async throws {
        let setup = try await Invitation()
        let phones = setup.phones
        _ = try await phones.bob.resolve()
        var snapshot = await phones.server.state
        snapshot.privateInvite = PrivateInvitationRoute(
            id: UUID(), inviterID: phones.alice.user, joinerID: phones.bob.user, expiresAt: setup.route.expiresAt
        )
        await phones.server.rewind(snapshot)
        try requireCodes(await phones.alice.resolve())
        #expect(await phones.server.attempts.isEmpty)
    }

    @Test(arguments: [true, false])
    func knowingThatTheRelationshipEndedRetiresEvenAnUnfinishedInvite(lostReply: Bool) async throws {
        let setup = try await Invitation()
        let phones = setup.phones
        var phone = lostReply ? phones.bob : phones.alice
        if lostReply {
            phone.losesProposalReply = true
            await #expect(throws: URLError.self) { try await phone.resolve() }
            phone.losesProposalReply = false
        } else {
            #expect(try await phone.resolve().state.automaticCheck == .invitation)
        }
        let before = await phones.server.state
        var separated = before
        separated.couple = nil
        separated.privateInvite = nil
        await phones.server.rewind(separated)
        #expect(try await phone.resolve().session?.identity.coupleID == nil)
        await phones.server.rewind(before)
        try requireCodes(await phone.resolve())
        #expect(await phones.server.attempts.isEmpty)
    }

    private func requireCodes(_ resolution: EncryptionResolution) throws {
        guard case .verify = resolution.state.phase else { throw RestoreError.unexpected }
        #expect(resolution.state.automaticCheck == nil)
        #expect(resolution.session?.identity.epochID == nil)
    }
}
