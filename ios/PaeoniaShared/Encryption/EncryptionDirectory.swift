import CryptoKit
import Foundation

package nonisolated struct EncryptionPerson: Codable, Sendable {
    @EncryptionID package var userID: UUID
    package let accounts: [EncryptionAccount]
    package let devices: [EncryptionDevice]
    package var installation: VaultInstallation?
    var historyID: UUID?
    var historyUpdate: String?
    /// The owner's installations that signed out (`InstallationPresence`).
    package var signedOut: [UUID]?

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case accounts, devices, installation
        case historyUpdate = "history_update"
        case historyID = "history_id"
        case signedOut = "signed_out"
    }

    /// Public history is trusted only backwards from a verified head.
    package func current() throws -> EncryptionAccount? {
        let ordered = accounts.sorted { $0.generation < $1.generation }
        var previous = "-"
        var seen = Set<UUID>()
        for (index, item) in ordered.enumerated() {
            guard item.userID == userID, seen.insert(item.archiveID).inserted,
                  item.generation == index + 1, item.predecessor == previous,
                  (item.supersededAt == nil) == (index == ordered.count - 1) else {
                throw ContentProtectionError.wrongContext
            }
            previous = item.transcript.transcriptHash
        }
        return ordered.last
    }

    package func account(_ id: UUID) throws -> EncryptionAccount {
        guard let account = accounts.first(where: { $0.archiveID == id }), account.userID == userID else {
            throw ContentProtectionError.missingKey
        }
        return account
    }

    package func device(_ id: UUID) throws -> EncryptionDevice {
        guard let device = devices.first(where: { $0.id == id }), device.userID == userID else {
            throw ContentProtectionError.missingKey
        }
        return device
    }

    func verifiedSigners() throws -> [UUID: VerifiedSigner] {
        var signers: [UUID: VerifiedSigner] = [:]
        for device in devices {
            guard signers[device.id] == nil else { throw ContentProtectionError.wrongContext }
            let issuer = try account(device.archiveID)
            signers[device.id] = try device.verified(under: issuer, historical: true)
        }
        return signers
    }
}

package nonisolated struct EncryptionDirectory: Decodable, Sendable {
    package let account: EncryptionPerson
    package let partner: EncryptionPerson?
    package let coupleID: UUID?
    package let epochs: [RelationshipEpoch]
    package let requests: [EncryptionRequest]
    package var privateInvite: PrivateInvitationRoute?
    /// This account's own requests that the other device or the partner declined.
    /// The server sends none when there are none.
    var declinedRequests: [UUID]?

    package init(
        account: EncryptionPerson,
        partner: EncryptionPerson?,
        coupleID: UUID?,
        epochs: [RelationshipEpoch],
        requests: [EncryptionRequest],
        privateInvite: PrivateInvitationRoute? = nil,
        declinedRequests: [UUID]? = nil
    ) {
        self.account = account
        self.partner = partner
        self.coupleID = coupleID
        self.epochs = epochs
        self.requests = requests
        self.privateInvite = privateInvite
        self.declinedRequests = declinedRequests
    }

    enum CodingKeys: String, CodingKey {
        case account, partner, epochs, requests
        case coupleID = "couple_id"
        case privateInvite = "private_invite"
        case declinedRequests = "declined_requests"
    }

    package func declined(_ request: UUID) -> Bool {
        declinedRequests?.contains(request) == true
    }

    func verifiedOwner(_ archive: PersonalArchive, installation: InstallationKeys) throws {
        guard let active = try account.current(), active.transcript == archive.account.transcript else {
            throw ContentProtectionError.revoked
        }
        let device = try account.device(installation.id)
        let local = try installation.proposal(userID: active.userID, archiveID: active.archiveID)
        guard device.transcript == local.transcript else { throw ContentProtectionError.wrongContext }
        _ = try device.verified(under: active)
    }

    func activePair() throws -> VerifiedPair {
        guard let coupleID, let partner, let own = try account.current(), let peer = try partner.current(),
              peer.userID != own.userID, peer.archiveID != own.archiveID else {
            throw ContentProtectionError.unverified
        }
        var previous = "-"
        var seen = Set<UUID>()
        for (index, epoch) in epochs.enumerated() {
            guard seen.insert(epoch.id).inserted, epoch.generation == index + 1, epoch.predecessor == previous,
                  epoch.coupleID == coupleID, epoch.endedAt != nil || index == epochs.count - 1 else {
                throw ContentProtectionError.wrongContext
            }
            previous = epoch.transcript.transcriptHash
        }
        return VerifiedPair(coupleID: coupleID, own: own, peer: peer, epochs: epochs)
    }

    package func session(
        archive: PersonalArchive, installation: InstallationKeys, pin: EncryptionPin?,
        received: [UUID: SymmetricKey] = [:]
    ) throws -> EncryptionSession {
        try verifiedOwner(archive, installation: installation)
        try pin?.checkOwner(archive.account)
        var signers = try account.verifiedSigners()
        var shared: [UUID: SymmetricKey] = [:]
        var current: RelationshipEpoch?
        var released: [UUID: SymmetricKey] = [:]
        if let pin, let partner, pin.couple == coupleID, let coupleID, pin.epoch != nil {
            let pair = try activePair()
            try pin.checkPair(pair)
            for (deviceID, signer) in try partner.verifiedSigners() {
                guard signers[deviceID] == nil else { throw ContentProtectionError.wrongContext }
                signers[deviceID] = signer
            }
            guard let active = pair.active, active.coupleID == coupleID, active.acceptedBy != nil else {
                throw ContentProtectionError.unverified
            }
            current = active
            shared = try openEpochs(archive: archive, partner: partner, active: active)
            for epoch in epochs where epoch.acceptedBy != nil && shared[epoch.id] == nil {
                released[epoch.id] = received[epoch.id]
            }
        }
        let identity = EncryptionIdentity(
            userID: account.userID, deviceID: installation.id,
            coupleID: current?.coupleID, partnerID: current == nil ? nil : partner?.userID, epochID: current?.id
        )
        return try EncryptionSession(
            identity: identity, archiveID: archive.account.archiveID, archiveKey: archive.key,
            signingKey: installation.signing, archives: archive.archiveKeys, epochs: shared, signers: signers,
            released: released, hasReplacedKeys: archive.account.generation > 1,
            invitationOwnerHash: archive.account.transcript.transcriptHash,
            partnerGuide: try? PartnerCheckChannel.Key(pair: activePair(), archive: archive)
        )
    }

    private func openEpochs(
        archive: PersonalArchive, partner: EncryptionPerson, active: RelationshipEpoch
    ) throws -> [UUID: SymmetricKey] {
        var result: [UUID: SymmetricKey] = [:]
        for epoch in epochs where epoch.acceptedBy != nil {
            let isCurrent = active.id == epoch.id
            let sender = epoch.creatorID == account.userID ? account : partner
            let recipient = epoch.creatorID == account.userID ? partner : account
            try epoch.verify(creator: sender, recipient: recipient, historical: !isCurrent)
            do {
                result[epoch.id] = try epoch.open(archive: archive, creator: sender)
            } catch ContentProtectionError.missingKey where !isCurrent {
                continue
            }
        }
        guard result[active.id] != nil else { throw ContentProtectionError.missingKey }
        return result
    }
}

package nonisolated struct VerifiedPair: Sendable {
    package let coupleID: UUID
    package let own: EncryptionAccount
    package let peer: EncryptionAccount
    package let epochs: [RelationshipEpoch]

    package init(coupleID: UUID, own: EncryptionAccount, peer: EncryptionAccount, epochs: [RelationshipEpoch]) {
        self.coupleID = coupleID
        self.own = own
        self.peer = peer
        self.epochs = epochs
    }

    package var active: RelationshipEpoch? { epochs.last.flatMap { $0.endedAt == nil ? $0 : nil } }
    package var next: Int { epochs.count + 1 }
    package var predecessor: String { epochs.last?.transcript.transcriptHash ?? "-" }

    /// Only the account being checked contributes to this fingerprint. The
    /// directory cannot vary a proposed peer or an epoch to tune our display.
    /// The two epoch signatures bind the relationship and both parties.
    package func code(from id: UUID) throws -> String {
        guard id == own.userID || id == peer.userID else { throw ContentProtectionError.wrongContext }
        let source = id == own.userID ? own : peer
        return VerificationCode.display("account-check1." + source.transcript)
    }

    package func confirm(_ input: String) throws {
        try VerificationCode.check(input, expected: code(from: peer.userID))
    }
}

package nonisolated enum VerificationCode {
    package static func display(_ transcript: String) -> String {
        let hex = Array(transcript.transcriptHash.prefix(32).uppercased())
        return stride(from: 0, to: hex.count, by: 4).map { String(hex[$0..<($0 + 4)]) }.joined(separator: " ")
    }

    package static func check(_ input: String, expected: String) throws {
        let clean = input.uppercased().filter { !$0.isWhitespace && $0 != "-" }
        guard clean == expected.replacingOccurrences(of: " ", with: "") else {
            throw ContentProtectionError.unverified
        }
    }
}
