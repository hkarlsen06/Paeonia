import Foundation

/// Only these two proofs can replace entering a partner code. The directory
/// may choose whether to offer an invite, never whose account to trust.
nonisolated struct AutomaticPartnerCheck: Sendable {
    let pair: VerifiedPair
    let invitation: PrivatePairingInvitation?
    let canPropose: Bool
    let reserved: RelationshipEpoch?

    var method: EncryptionAccessState.AutomaticCheck { invitation == nil ? .continuity : .invitation }
    var waitingForProposal: Bool { !canPropose && pair.active == nil }

    private init(
        pair: VerifiedPair, invitation: PrivatePairingInvitation? = nil,
        canPropose: Bool, reserved: RelationshipEpoch? = nil
    ) {
        self.pair = pair
        self.invitation = invitation
        self.canPropose = canPropose
        self.reserved = reserved
    }

    enum Decision {
        case manual
        case waitForInvitation
        case confirm(AutomaticPartnerCheck)
    }

    static func decision(
        _ directory: EncryptionDirectory, pair: VerifiedPair,
        endpoint: EncryptionCoordinator.Endpoint, vault: EncryptionVault, pins: [EncryptionPin]
    ) -> Decision {
        do {
            guard let check = try authorize(
                directory, pair: pair, endpoint: endpoint, vault: vault, pins: pins
            ) else { return .manual }
            return check.waitingForProposal ? .waitForInvitation : .confirm(check)
        } catch ContentProtectionError.locked where directory.privateInvite != nil {
            // WhenUnlockedThisDeviceOnly can be unavailable during a
            // background refresh. Wait for the next check after unlock.
            return .waitForInvitation
        } catch {
            return .manual
        }
    }

    private static func authorize(
        _ directory: EncryptionDirectory, pair: VerifiedPair,
        endpoint: EncryptionCoordinator.Endpoint, vault: EncryptionVault, pins: [EncryptionPin]
    ) throws -> Self? {
        guard pair.own.transcript == endpoint.archive.account.transcript else { return nil }
        let remembered = try EncryptionPin.highest(pins, for: pair.coupleID)
        if let remembered {
            return try rotation(directory, pair: pair, endpoint: endpoint, vault: vault, previous: remembered)
        }
        guard let route = directory.privateInvite,
              pair.epochs.isEmpty || (pair.epochs.count == 1 && pair.active != nil) else { return nil }
        let store = EncryptionInvitationStore(vault.storage)
        guard let invite = try store.credential(route, pair: pair) else { return nil }
        let joiner = route.joinerID == vault.user
        let reservation = try store.claim(invite.id)
        let candidate = Self(pair: pair, invitation: invite, canPropose: joiner, reserved: reservation)
        if let epoch = pair.active ?? reservation {
            try candidate.checkFirstProposal(epoch, directory: directory, endpoint: endpoint)
        }
        return candidate
    }

    private func checkFirstProposal(
        _ epoch: RelationshipEpoch, directory: EncryptionDirectory, endpoint: EncryptionCoordinator.Endpoint
    ) throws {
        let creator = canPropose ? pair.own : pair.peer
        let receiver = canPropose ? pair.peer : pair.own
        guard let invitation, epoch.generation == 1, epoch.predecessor == "-", epoch.coupleID == pair.coupleID,
              epoch.creatorID == creator.userID, let other = directory.partner,
              epoch.creatorArchiveID == creator.archiveID, epoch.partnerArchiveID == receiver.archiveID,
              try epoch.signedWith(invitation) else { throw ContentProtectionError.unverified }
        if let reserved {
            guard reserved.transcript == epoch.transcript, reserved.signature == epoch.signature else {
                throw ContentProtectionError.conflictingRevision
            }
        } else if canPropose || epoch.acceptedBy != nil {
            // This installation never sent that proposal or acceptance.
            throw ContentProtectionError.unverified
        }
        if let signer = canPropose ? epoch.senderDeviceID : epoch.acceptedBy {
            guard signer == endpoint.keys.id else { throw ContentProtectionError.wrongContext }
        }
        let sender = canPropose ? directory.account : other
        try epoch.verify(creator: sender, recipient: canPropose ? other : directory.account, historical: false)
        _ = try epoch.open(archive: endpoint.archive, creator: sender)
    }

    enum InvitationReservationError: Error { case locked, failed }

    func reserve(_ epoch: RelationshipEpoch, vault: EncryptionVault) throws {
        if let invitation {
            do {
                try EncryptionInvitationStore(vault.storage).reserve(epoch, for: invitation)
            } catch ContentProtectionError.locked {
                throw InvitationReservationError.locked
            } catch {
                throw InvitationReservationError.failed
            }
        } else {
            try vault.rememberRotatedProposal(epoch)
        }
    }
}

private nonisolated extension AutomaticPartnerCheck {
    static func rotation(
        _ directory: EncryptionDirectory, pair: VerifiedPair, endpoint: EncryptionCoordinator.Endpoint,
        vault: EncryptionVault, previous: EncryptionPin
    ) throws -> Self? {
        guard !previous.ended, pair.own.generation > 1, previous.generation == pair.own.generation - 1,
              previous.accountHash == pair.own.predecessor, previous.partnerHash == pair.peer.transcript.transcriptHash,
              previous.epochNumber > 0, pair.epochs.count >= previous.epochNumber,
              pair.epochs.count - previous.epochNumber == (pair.active == nil ? 0 : 1),
              let stamp = try vault.rotationStamp(for: pair.own), let peer = directory.partner,
              stamp.previous == previous, stamp.installation == endpoint.keys.id,
              let receipt = try VaultReceipt(owner: directory.account), receipt.evidence.kind == "rotate",
              receipt.evidence.deviceID == stamp.installation, receipt.evidence.previousDeviceID == stamp.rotatedBy
        else { return nil }

        let prior = pair.epochs[previous.epochNumber - 1]
        guard prior.endedAt != nil, prior.transcript.transcriptHash == previous.epochHash,
              prior.acceptedBy != nil, prior.id == previous.epoch,
              let saved = try vault.savedEpoch(prior.transcript.transcriptHash, accepted: true),
              prior.signature == saved.signature, prior.acceptedBy == saved.acceptedBy,
              prior.acceptance == saved.acceptance else { return nil }
        let peerSigner = try peer.device(stamp.peerDevice)
        _ = try peerSigner.verified(under: pair.peer)
        let peerStarted = prior.creatorID == peer.userID
        try prior.verify(
            creator: peerStarted ? peer : directory.account,
            recipient: peerStarted ? directory.account : peer, historical: true
        )
        let reserved = try vault.rotatedProposal(for: pair.own.archiveID)
        if let active = pair.active ?? reserved {
            guard let reserved, active.creatorID == vault.user, active.senderDeviceID == endpoint.keys.id,
                  active.transcript == reserved.transcript, active.signature == reserved.signature,
                  active.coupleID == pair.coupleID, active.predecessor == previous.epochHash,
                  active.generation == previous.epochNumber + 1 else { return nil }
            try active.verify(creator: directory.account, recipient: peer, historical: false)
            _ = try active.open(archive: endpoint.archive, creator: directory.account)
        }
        return Self(pair: pair, canPropose: true, reserved: reserved)
    }
}
