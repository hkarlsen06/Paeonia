import Foundation

nonisolated extension EncryptionVault {
    struct RotationStamp: Codable {
        let previous: EncryptionPin
        let installation: UUID
        let rotatedBy: UUID
        let peerDevice: UUID
    }

    /// A user explicitly removed other devices on this installation. Keep
    /// its prior check of the unchanged partner. This grants the partner no
    /// corresponding permission to accept a replacement account silently.
    func prepareRotation(
        in directory: EncryptionDirectory, current: EncryptionCoordinator.Endpoint,
        next: EncryptionAccount, installation: UUID
    ) throws {
        guard let peer = directory.partner, let pair = try? directory.activePair(),
              let epoch = pair.active, let accepted = epoch.acceptedBy,
              let pin = try EncryptionPin.highest(pins(), for: pair.coupleID), !pin.ended,
              let local = try item(pin.itemName), try JSONDecoder().decode(EncryptionPin.self, from: local) == pin,
              let hash = pin.epochHash, try item("receipt.accepted." + hash) != nil,
              let receipt = try savedEpoch(hash, accepted: true), receipt.acceptedBy == accepted,
              receipt.signature == epoch.signature, receipt.acceptance == epoch.acceptance,
              pair.own.transcript == current.archive.account.transcript,
              pair.own.transcript.transcriptHash == next.predecessor else { return }
        try pin.checkPair(pair)
        let first = epoch.creatorID == user
        let signer = first ? epoch.senderDeviceID : accepted
        guard signer == current.keys.id else { return }
        try epoch.verify(
            creator: first ? directory.account : peer, recipient: first ? peer : directory.account, historical: false
        )
        _ = try epoch.open(archive: current.archive, creator: first ? directory.account : peer)
        let stamp = RotationStamp(
            previous: pin, installation: installation, rotatedBy: signer,
            peerDevice: first ? accepted : epoch.senderDeviceID
        )
        try put(JSONEncoder().encode(stamp), at: "direct-rotation." + next.transcript.transcriptHash)
    }

    func rotationStamp(for account: EncryptionAccount) throws -> RotationStamp? {
        try item("direct-rotation." + account.transcript.transcriptHash).map {
            try JSONDecoder().decode(RotationStamp.self, from: $0)
        }
    }

    func rememberRotatedProposal(_ epoch: RelationshipEpoch) throws {
        if let existing = try rotatedProposal(for: epoch.creatorArchiveID) {
            guard epoch.transcript == existing.transcript, epoch.signature == existing.signature else {
                throw ContentProtectionError.conflictingRevision
            }
        } else {
            try put(JSONEncoder().encode(epoch), at: "direct-proposal." + epoch.creatorArchiveID.encryptionID)
        }
    }

    func rotatedProposal(for archive: UUID) throws -> RelationshipEpoch? {
        try item("direct-proposal." + archive.encryptionID).map {
            try JSONDecoder().decode(RelationshipEpoch.self, from: $0)
        }
    }
}
