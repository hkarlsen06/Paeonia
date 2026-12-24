import CryptoKit
import Foundation

package nonisolated struct RelationshipEpoch: Codable, Sendable {
    @EncryptionID package var id: UUID
    @EncryptionID package var coupleID: UUID
    @EncryptionID var creatorID: UUID
    @EncryptionID var creatorArchiveID: UUID
    @EncryptionID var partnerArchiveID: UUID
    @EncryptionID var senderDeviceID: UUID
    package let generation: Int
    package let predecessor: String
    package var envelope = Data()
    package var signature = Data()
    var acceptedBy: UUID?
    package var acceptance: Data?
    package var endedAt: String?
    var senderEvidence: EncryptionDevice?
    var acceptanceEvidence: EncryptionDevice?

    enum CodingKeys: String, CodingKey {
        case id, generation, predecessor, envelope, signature, acceptance
        case coupleID = "couple_id"
        case creatorID = "creator_id"
        case creatorArchiveID = "creator_archive_id"
        case partnerArchiveID = "partner_archive_id"
        case senderDeviceID = "sender_device_id"
        case acceptedBy = "accepted_by"
        case endedAt = "ended_at"
        case senderEvidence = "sender_evidence"
        case acceptanceEvidence = "acceptance_evidence"
    }

    private struct Envelopes: Codable {
        let creatorHash: String
        let recipientHash: String
        let creator: Data
        let recipient: Data
        var inviteProof: Data?
        var scanProof: Data?

        func challenge(_ epoch: RelationshipEpoch) -> String {
            [
                epoch.context, creatorHash, recipientHash,
                creator.base64EncodedString(), recipient.base64EncodedString()
            ].joined(separator: ".")
        }
    }

    private var context: String {
        [
            "epoch1", coupleID.encryptionID, id.encryptionID, String(generation), predecessor,
            creatorID.encryptionID, creatorArchiveID.encryptionID, partnerArchiveID.encryptionID,
            senderDeviceID.encryptionID
        ].joined(separator: ".")
    }

    package var transcript: String { context + "." + envelope.base64EncodedString() }

    /// The same live proposal on the two screens, including its acceptance state.
    var comparisonID: String {
        [transcript, signature.base64EncodedString(), acceptedBy?.encryptionID ?? "-",
         acceptance?.base64EncodedString() ?? "-"].joined(separator: ".").transcriptHash
    }

    func scanResponse(in directory: EncryptionDirectory) throws -> PartnerScanResponse? {
        guard acceptedBy == nil, let partner = directory.partner else { return nil }
        let wraps = try JSONDecoder().decode(Envelopes.self, from: envelope)
        guard let proof = wraps.scanProof, wraps.inviteProof == nil else { return nil }
        try verify(creator: partner, recipient: directory.account, historical: false)
        return .init(proof: proof, challenge: wraps.challenge(self).transcriptHash)
    }

    func wasScanned(by installation: UUID) -> Bool {
        guard senderDeviceID == installation,
              let wraps = try? JSONDecoder().decode(Envelopes.self, from: envelope) else { return false }
        return wraps.scanProof != nil && wraps.inviteProof == nil
    }

    private func acceptanceMessage(_ id: UUID) -> String {
        ["accept1", transcript.transcriptHash, id.encryptionID].joined(separator: ".")
    }

    package static func propose(
        _ pair: VerifiedPair, code: String, scan: PartnerScan? = nil,
        archive: PersonalArchive, installation: InstallationKeys
    ) throws -> Self {
        try pair.confirm(code)
        return try makeProposal(pair, invite: nil, scan: scan, archive: archive, installation: installation)
    }

    package static func propose(
        _ automatic: AutomaticPartnerCheck, archive: PersonalArchive, installation: InstallationKeys
    ) throws -> Self {
        guard automatic.canPropose else { throw ContentProtectionError.unverified }
        return try makeProposal(
            automatic.pair, invite: automatic.invitation, archive: archive, installation: installation
        )
    }

    private static func makeProposal(
        _ pair: VerifiedPair, invite: InvitationCredential?, scan: PartnerScan? = nil,
        archive: PersonalArchive, installation: InstallationKeys
    ) throws -> Self {
        guard pair.active == nil, pair.own.transcript == archive.account.transcript else {
            throw ContentProtectionError.wrongContext
        }
        var epoch = Self(
            id: UUID(), coupleID: pair.coupleID, creatorID: pair.own.userID, creatorArchiveID: pair.own.archiveID,
            partnerArchiveID: pair.peer.archiveID, senderDeviceID: installation.id, generation: pair.next,
            predecessor: pair.predecessor
        )
        let key = SymmetricKey(size: .bits256).encryptionBytes
        var material = try Envelopes(
            creatorHash: pair.own.transcript.transcriptHash, recipientHash: pair.peer.transcript.transcriptHash,
            creator: KeyTransfer.seal(
                key, to: pair.own.agreement, from: archive.agreement, context: Data((epoch.context + ".creator").utf8)
            ),
            recipient: KeyTransfer.seal(
                key, to: pair.peer.agreement, from: archive.agreement,
                context: Data((epoch.context + ".recipient").utf8)
            )
        )
        if let invite { material.inviteProof = invite.proof(for: material.challenge(epoch)) }
        if let scan { material.scanProof = scan.proof(for: material.challenge(epoch).transcriptHash) }
        epoch.envelope = try JSONEncoder().encode(material)
        epoch.signature = try epoch.transcript.signed(by: installation.signing)
        return epoch
    }

    package func confirming(
        _ directory: EncryptionDirectory, code: String, archive: PersonalArchive, installation: InstallationKeys
    ) throws -> Data {
        let pair = try directory.activePair()
        try pair.confirm(code)
        return try confirmVerified(directory, archive: archive, installation: installation)
    }

    func signedWith(_ invitation: InvitationCredential) throws -> Bool {
        let wraps = try JSONDecoder().decode(Envelopes.self, from: envelope)
        guard let tag = wraps.inviteProof, wraps.scanProof == nil else { return false }
        return invitation.authenticates(tag, proposal: wraps.challenge(self))
    }

    package func confirming(
        _ directory: EncryptionDirectory, automatic: AutomaticPartnerCheck, archive: PersonalArchive,
        installation: InstallationKeys
    ) throws -> Data {
        guard !automatic.canPropose, let invitation = automatic.invitation,
              automatic.pair.active?.transcript == transcript, try signedWith(invitation) else {
            throw ContentProtectionError.unverified
        }
        return try confirmVerified(directory, archive: archive, installation: installation)
    }

    private func confirmVerified(
        _ directory: EncryptionDirectory, archive: PersonalArchive, installation: InstallationKeys
    ) throws -> Data {
        let pair = try directory.activePair()
        try directory.verifiedOwner(archive, installation: installation)
        guard pair.active?.transcript == transcript, let partner = directory.partner,
              pair.peer.userID == creatorID, acceptedBy == nil else { throw ContentProtectionError.wrongContext }
        try verify(creator: partner, recipient: directory.account, historical: false)
        _ = try open(archive: archive, creator: partner)
        return try acceptanceMessage(installation.id).signed(by: installation.signing)
    }

    package func verify(creator: EncryptionPerson, recipient: EncryptionPerson, historical: Bool) throws {
        guard creator.userID == creatorID, creator.userID != recipient.userID, historical || endedAt == nil else {
            throw ContentProtectionError.wrongContext
        }
        guard historical || acceptedBy != nil || (senderEvidence == nil && acceptanceEvidence == nil) else {
            throw ContentProtectionError.unverified
        }
        let sender = try creator.signer(of: senderDeviceID, evidence: senderEvidence)
        let source = try creator.account(creatorArchiveID)
        let destination = try recipient.account(partnerArchiveID)
        let signer = try sender.verified(under: source, historical: historical)
        try transcript.verify(signature: signature, key: signer.key)
        let wraps = try JSONDecoder().decode(Envelopes.self, from: envelope)
        guard wraps.creatorHash == source.transcript.transcriptHash,
              wraps.recipientHash == destination.transcript.transcriptHash else {
            throw ContentProtectionError.wrongContext
        }
        if let acceptedBy, let acceptance {
            let device = try recipient.signer(of: acceptedBy, evidence: acceptanceEvidence)
            let receiver = try device.verified(under: destination, historical: historical)
            try acceptanceMessage(acceptedBy).verify(signature: acceptance, key: receiver.key)
        } else if acceptedBy != nil || acceptance != nil || acceptanceEvidence != nil {
            throw ContentProtectionError.invalidSignature
        }
    }

    package func open(archive: PersonalArchive, creator: EncryptionPerson) throws -> SymmetricKey {
        let wraps = try JSONDecoder().decode(Envelopes.self, from: envelope)
        let own = creatorID == archive.account.userID
        let accountID = own ? creatorArchiveID : partnerArchiveID
        let source = try creator.account(creatorArchiveID)
        let raw = try KeyTransfer.open(
            own ? wraps.creator : wraps.recipient, using: archive.agreement(for: accountID),
            from: source.agreement, context: Data((context + (own ? ".creator" : ".recipient")).utf8)
        )
        guard raw.count == 32 else { throw ContentProtectionError.malformed }
        return SymmetricKey(data: raw)
    }
}
