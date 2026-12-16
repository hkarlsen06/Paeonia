import CryptoKit
import Foundation

nonisolated struct VerifiedSigner: Sendable {
    let author: UUID
    let archive: UUID
    let key: P256.Signing.PublicKey
    /// A retired certificate authenticates historical records only.
    var retired = false
}

/// Only verified certificates and the current relationship's keys belong in this snapshot.
/// The app replaces it atomically on a change of identity, membership or approval.
nonisolated struct EncryptionSession: Sendable {
    let identity: EncryptionIdentity
    let archiveID: UUID
    let archiveKey: SymmetricKey
    let signingKey: P256.Signing.PrivateKey
    let archives: [UUID: SymmetricKey]
    let epochs: [UUID: SymmetricKey]
    let signers: [UUID: VerifiedSigner]
    var released: [UUID: SymmetricKey] = [:]
    var releasedItems: [String: SymmetricKey] = [:]
    var hasReplacedKeys = false
    /// Only supplied after verifying the local account against this directory.
    var invitationOwnerHash: String?
    var partnerGuide: PartnerCheckChannel.Key?
    private(set) var historyRevision: UUID?

    /// A local cache stamp. Only public identifiers go into it. An approval
    /// can add history without changing the signed-in device or active epoch.
    mutating func updateHistoryRevision(grants: Set<UUID>) {
        var hash = SHA256()
        // Distinguish full epochs from the restricted keys released by a partner.
        let components = [
            Array(archives.keys), Array(epochs.keys), Array(released.keys), Array(grants), Array(signers.keys)
        ]
        for group in components {
            let ids = group.map(\.encryptionID).sorted().joined(separator: ",")
            hash.update(data: Data((ids + ".").utf8))
        }
        historyRevision = hash.finalize().withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
    }

    func relationshipKey(for id: UUID) throws -> SymmetricKey {
        guard identity.coupleID != nil, identity.partnerID != nil, let key = epochs[id] else {
            throw ContentProtectionError.missingKey
        }
        return key
    }

    /// A released-history grant is a derived key, never the epoch secret. It
    /// cannot derive a gated item's wrapping key or a game's comparison tags.
    func sharedKey(for id: UUID) throws -> SymmetricKey {
        if let key = released[id] { return key }
        return try derive("shared", epoch: id)
    }

    func wrappingKey(for header: SealedContentHeader) throws -> SymmetricKey {
        guard let epoch = header.epoch, let couple = header.couple, identity.coupleID == couple else {
            throw ContentProtectionError.wrongContext
        }
        if header.binding.audience == .gated {
            let id = header.encoded.transcriptHash
            if let key = releasedItems[id] { return key }
            return try derive("gate." + id, epoch: epoch)
        }
        if ["call_signal", "live_frame"].contains(header.binding.kind) {
            guard epoch == identity.epochID, signers[header.device]?.retired == false else {
                throw ContentProtectionError.revoked
            }
            return try derive("live", epoch: epoch)
        }
        return try sharedKey(for: epoch)
    }

    private func derive(_ scope: String, epoch: UUID) throws -> SymmetricKey {
        try HKDF<SHA256>.deriveKey(
            inputKeyMaterial: relationshipKey(for: epoch),
            info: Data(("no.paeonia.p1." + scope + "." + epoch.encryptionID).utf8), outputByteCount: 32
        )
    }
}
