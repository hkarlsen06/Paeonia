import Foundation

extension Proof {
    static func privateInvite(_ config: Run, _ alice: Phone, _ bob: Phone) async throws {
        for phone in [alice, bob] {
            try require(try await phone.update() == .ready, "personal vault before pairing")
            try require(try phone.client.encryption.requireIdentity().coupleID == nil, "new account before pairing")
        }
        let inviter = LivePairingGateway(client: alice.client)
        let joiner = LivePairingGateway(client: bob.client)
        let expires = Date(timeIntervalSinceNow: 3600)
        let invite = try await inviter.createInvite(
            operation: .init(clientID: UUID(), clientSequence: 1), expiresAt: expires
        )
        let outgoing = try EncryptionInvitationStore(alice.storage).share(
            id: invite.id, code: invite.code, expiresAt: expires,
            accountHash: alice.client.encryption.invitationOwner(config.alice.id, online: false)
        )
        let url = try outgoing.url
        try InvitationWire.watch(url, home: config.home)

        // Only the serialized URL crosses from one phone to the other. The
        // receiving phone saves it in its own inbox before previewing the code.
        let serialized = Data(url.absoluteString.utf8)
        guard let received = URL(dataRepresentation: serialized, relativeTo: nil) else {
            throw Failure(check: "private link serialization")
        }
        let inbox = EncryptionInvitationStore(LocalStorage(base: config.home, install: "second-inbox"))
        let reference = try inbox.capture(PrivatePairingInvitation(url: received))
        let credential = try inbox.incoming(reference)
        guard let preview = try await joiner.previewInvite(inviteCode: credential.code),
              !preview.hasSafetyWarning, !preview.canRestore, !preview.restoreRequested,
              preview.inviterUserID == config.alice.id else { throw Failure(check: "public preview") }
        let snapshot = EncryptionInvitationStore.Preview(
            id: preview.inviteID, code: credential.code, expiresAt: preview.expiresAt, inviterID: preview.inviterUserID
        )
        try EncryptionInvitationStore(bob.storage).stage(
            credential, preview: snapshot,
            accountHash: bob.client.encryption.invitationOwner(config.bob.id, online: true)
        )
        try inbox.discard(reference)
        guard let couple = try await joiner.acceptInvite(
            inviteCode: credential.code, operation: .init(clientID: UUID(), clientSequence: 1),
            startedOn: nil, restore: false, privateInviteID: credential.id
        ) else { throw Failure(check: "private invitation accepted") }
        try await finishPrivateInvite(config, alice, bob, invitation: credential.id, couple: couple)
        try InvitationWire.checkCoverage()
        print("Both phones verified a private invite after lost replies without entering codes")
    }

    private static func finishPrivateInvite(
        _ config: Run, _ alice: Phone, _ bob: Phone, invitation: UUID, couple: UUID
    ) async throws {
        let waiting = try await alice.resolve()
        guard case .awaitingConfirmation = waiting.state.phase, waiting.state.automaticCheck == .invitation,
              waiting.session?.identity.epochID == nil else { throw Failure(check: "issuer waiting for invitation proof") }

        // Interrupt both replies after the real server has committed. Each
        // relaunched coordinator must recover the same signed proposal.
        try await bob.loseCompletion()
        let recipient = try Phone(config.bob, config, "second")
        let proposed = try await recipient.resolve()
        guard case .awaitingConfirmation = proposed.state.phase, proposed.state.automaticCheck == .invitation,
              proposed.session?.identity.epochID == nil,
              let reserved = try EncryptionInvitationStore(recipient.storage).claim(invitation),
              reserved.coupleID == couple, reserved.creatorID == config.bob.id, reserved.acceptedBy == nil
        else { throw Failure(check: "unconfirmed proposal after restart") }
        try await alice.loseCompletion()
        let issuer = try Phone(config.alice, config, "first")
        for phone in [issuer, recipient] {
            let checked = try await phone.resolve()
            guard checked.state.phase == .ready, checked.state.checkedPair?.method == .invitation,
                  checked.session?.identity.epochID == reserved.id,
                  let directory = checked.verifiedDirectory, directory.coupleID == couple,
                  directory.epochs.count == 1, let epoch = directory.epochs.first,
                  epoch.transcript == reserved.transcript, epoch.signature == reserved.signature,
                  epoch.acceptedBy != nil, epoch.acceptance != nil,
                  try phone.storage.names(synchronized: true).allSatisfy({ !EncryptionInvitationStore.isCredential($0) })
            else { throw Failure(check: "recovered private invitation agreement") }
        }
        try await requireAgreement(issuer, recipient)
    }
}
