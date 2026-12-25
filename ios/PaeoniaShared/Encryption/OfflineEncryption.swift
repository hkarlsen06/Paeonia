import CryptoKit
import Foundation

/// The authenticated local route must still identify the same active relationship.
package nonisolated struct OfflineMembership: Equatable, Sendable {
    package let owner: UUID
    package let couple: UUID
    package let partner: UUID

    package init(owner: UUID, couple: UUID, partner: UUID) {
        self.owner = owner
        self.couple = couple
        self.partner = partner
    }

    package func matches(_ identity: EncryptionIdentity) -> Bool {
        identity.userID == owner && identity.coupleID == couple && identity.partnerID == partner &&
            identity.epochID != nil
    }
}

/// An offline read repeats certificate, pin and epoch checks without asking the
/// coordinator to enroll, grant history, synchronize receipts or repair a directory.
package nonisolated struct OfflineEncryption: Sendable {
    package let session: EncryptionSession
    package let checkedAt: Date

    package init(session: EncryptionSession, checkedAt: Date) {
        self.session = session
        self.checkedAt = checkedAt
    }

    private struct Snapshot: Codable {
        let owner: EncryptionPerson
        let partner: EncryptionPerson
        let epochs: [RelationshipEpoch]
        let checkedAt: Date
    }

    private struct Record: Codable {
        let sealed: Data
        let signature: Data

        static func message(_ sealed: Data) -> String { "offline1." + sealed.base64EncodedString() }
    }

    package static func seal(_ result: EncryptionResolution, checkedAt: Date) throws -> Data {
        guard result.state.phase == .ready,
              let directory = result.verifiedDirectory, let partner = directory.partner,
              let session = result.session, let couple = directory.coupleID,
              session.identity.coupleID == couple, session.identity.partnerID == partner.userID,
              session.identity.userID == directory.account.userID,
              let head = try directory.account.current(), head.archiveID == session.archiveID,
              let active = try directory.activePair().active, active.acceptance != nil,
              active.id == session.identity.epochID else { throw ContentProtectionError.unverified }
        let device = try directory.account.device(session.identity.deviceID).verified(under: head)
        guard device.key.x963Representation == session.signingKey.publicKey.x963Representation else {
            throw ContentProtectionError.wrongContext
        }
        let snapshot = Snapshot(
            owner: publicHistory(directory.account), partner: publicHistory(partner),
            epochs: directory.epochs, checkedAt: checkedAt
        )
        let binding = context(owner: directory.account.userID, couple: couple, device: session.identity.deviceID)
        let box = try AES.GCM.seal(
            JSONEncoder().encode(snapshot), using: key(session.archiveKey, binding), authenticating: binding
        )
        guard let sealed = box.combined else { throw ContentProtectionError.malformed }
        let proof = try Record.message(sealed).signed(by: session.signingKey)
        return try JSONEncoder().encode(Record(sealed: sealed, signature: proof))
    }

    package static func open(
        _ bytes: Data, vault: EncryptionVault, membership: OfflineMembership, now: Date = .now
    ) throws -> Self {
        guard vault.user == membership.owner else { throw ContentProtectionError.wrongContext }
        let pins = try vault.pins()
        guard let owner = pins.filter({ $0.couple == nil }).max(by: { $0.generation < $1.generation }),
              let receipt = try vault.receipt(owner.accountHash) else { throw ContentProtectionError.missingKey }
        let head = receipt.account
        let current = try EncryptionPin.highWater(pins, owner: head)
        guard let pin = try EncryptionPin.highest(current, for: membership.couple), !pin.ended,
              let keys = try vault.installation(for: head.archiveID),
              let secret = try vault.secret(for: head.archiveID, synchronized: false)
        else { throw ContentProtectionError.revoked }
        if let synced = try vault.secret(for: head.archiveID, synchronized: true), synced != secret {
            throw ContentProtectionError.conflictingRevision
        }
        let archive = try PersonalArchive.recover(head, userID: vault.user, secret: secret)
        let record = try JSONDecoder().decode(Record.self, from: bytes)
        try Record.message(record.sealed).verify(signature: record.signature, key: keys.signing.publicKey)
        let binding = context(owner: vault.user, couple: membership.couple, device: keys.id)
        let plain = try AES.GCM.open(
            AES.GCM.SealedBox(combined: record.sealed), using: key(archive.key, binding), authenticating: binding
        )
        let snapshot = try JSONDecoder().decode(Snapshot.self, from: plain)
        guard snapshot.checkedAt <= now, snapshot.partner.userID == membership.partner,
              snapshot.owner.userID == vault.user else { throw ContentProtectionError.wrongContext }
        let directory = EncryptionDirectory(
            account: snapshot.owner, partner: snapshot.partner, coupleID: membership.couple,
            epochs: snapshot.epochs, requests: []
        )
        try directory.account.checkAncestry(pins)
        try verify(directory, receipt: receipt, pin: pin, vault: vault)
        let release = archive.released
        let history = release?.coupleID == membership.couple ? release?.epochs ?? [:] : [:]
        var session = try directory.session(
            archive: archive, installation: keys, pin: pin, received: history.mapValues { .init(data: $0) }
        )
        guard membership.matches(session.identity) else { throw ContentProtectionError.wrongContext }
        // Lets the server's approval of these same keys keep reads that already started. History
        // granted by a partner is not saved here, so a phone with grants still starts those again.
        session.updateHistoryRevision(grants: [])
        return Self(session: session, checkedAt: snapshot.checkedAt)
    }

    private static func verify(
        _ directory: EncryptionDirectory, receipt: VaultReceipt, pin: EncryptionPin, vault: EncryptionVault
    ) throws {
        let pair = try directory.activePair()
        try pin.checkPair(pair)
        guard let hash = pin.epochHash, let active = pair.active,
              let saved = try vault.savedEpoch(hash, accepted: true), saved.endedAt == nil,
              saved.transcript == active.transcript, saved.signature == active.signature,
              saved.acceptedBy == active.acceptedBy, saved.acceptance == active.acceptance,
              receipt.account.transcript == pair.own.transcript else { throw ContentProtectionError.revoked }
        if receipt.evidence.kind == "create" || receipt.evidence.kind == "rotate" {
            let previous = directory.account.accounts.first { $0.generation == pair.own.generation - 1 }
            try receipt.validate(predecessor: previous, directory: directory.account)
        }
    }

    /// Never cache backups, private keys, pending approvals or history grants here.
    private static func publicHistory(_ person: EncryptionPerson) -> EncryptionPerson {
        let records = person.accounts.map { account in
            var copy = account
            copy.backup = nil
            copy.signature = nil
            return copy
        }
        return EncryptionPerson(userID: person.userID, accounts: records, devices: person.devices)
    }

    private static func context(owner: UUID, couple: UUID, device: UUID) -> Data {
        Data(["no.paeonia.offline.v1", owner.encryptionID, couple.encryptionID, device.encryptionID]
            .joined(separator: ".").utf8)
    }

    private static func key(_ archiveKey: SymmetricKey, _ binding: Data) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: archiveKey, info: binding, outputByteCount: 32)
    }
}
