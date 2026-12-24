import CryptoKit
import Foundation

package nonisolated struct VerifiedSigner: Sendable {
    package let author: UUID
    package let archive: UUID
    package let key: P256.Signing.PublicKey
    /// A retired certificate authenticates historical records only.
    package var retired = false

    package init(author: UUID, archive: UUID, key: P256.Signing.PublicKey, retired: Bool = false) {
        self.author = author
        self.archive = archive
        self.key = key
        self.retired = retired
    }
}

/// Only verified certificates and the current relationship's keys belong in this snapshot.
/// The app replaces it atomically on a change of identity, membership or approval.
package nonisolated struct EncryptionSession: Sendable {
    package let identity: EncryptionIdentity
    package let archiveID: UUID
    package let archiveKey: SymmetricKey
    package let signingKey: P256.Signing.PrivateKey
    package let archives: [UUID: SymmetricKey]
    package let epochs: [UUID: SymmetricKey]
    package let signers: [UUID: VerifiedSigner]
    package var released: [UUID: SymmetricKey] = [:]
    var releasedItems: [String: SymmetricKey] = [:]
    var hasReplacedKeys = false
    /// Only supplied after verifying the local account against this directory.
    var invitationOwnerHash: String?
    var partnerGuide: PartnerCheckChannel.Key?
    private(set) var historyRevision: UUID?
    /// Pre-derived per-epoch HKDF keys so repeated content/live unwraps avoid re-running HKDF.
    private let derivedSharedKeys: [UUID: SymmetricKey]
    private let derivedLiveKeys: [UUID: SymmetricKey]

    package init(
        identity: EncryptionIdentity,
        archiveID: UUID,
        archiveKey: SymmetricKey,
        signingKey: P256.Signing.PrivateKey,
        archives: [UUID: SymmetricKey],
        epochs: [UUID: SymmetricKey],
        signers: [UUID: VerifiedSigner],
        released: [UUID: SymmetricKey] = [:],
        releasedItems: [String: SymmetricKey] = [:],
        hasReplacedKeys: Bool = false,
        invitationOwnerHash: String? = nil,
        partnerGuide: PartnerCheckChannel.Key? = nil,
        historyRevision: UUID? = nil
    ) {
        self.identity = identity
        self.archiveID = archiveID
        self.archiveKey = archiveKey
        self.signingKey = signingKey
        self.archives = archives
        self.epochs = epochs
        self.signers = signers
        self.released = released
        self.releasedItems = releasedItems
        self.hasReplacedKeys = hasReplacedKeys
        self.invitationOwnerHash = invitationOwnerHash
        self.partnerGuide = partnerGuide
        self.historyRevision = historyRevision

        if identity.coupleID != nil, identity.partnerID != nil, !epochs.isEmpty {
            var shared: [UUID: SymmetricKey] = [:]
            shared.reserveCapacity(epochs.count)
            for (id, key) in epochs {
                shared[id] = Self.deriveKey("shared", epoch: id, inputKeyMaterial: key)
            }
            derivedSharedKeys = shared
            if let currentEpoch = identity.epochID, let currentKey = epochs[currentEpoch] {
                let liveKey = Self.deriveKey("live", epoch: currentEpoch, inputKeyMaterial: currentKey)
                derivedLiveKeys = [currentEpoch: liveKey]
            } else {
                derivedLiveKeys = [:]
            }
        } else {
            derivedSharedKeys = [:]
            derivedLiveKeys = [:]
        }
    }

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
        if let cached = derivedSharedKeys[id] { return cached }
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
            if let cached = derivedLiveKeys[epoch] { return cached }
            return try derive("live", epoch: epoch)
        }
        return try sharedKey(for: epoch)
    }

    private func derive(_ scope: String, epoch: UUID) throws -> SymmetricKey {
        Self.deriveKey(scope, epoch: epoch, inputKeyMaterial: try relationshipKey(for: epoch))
    }

    private static func deriveKey(
        _ scope: String,
        epoch: UUID,
        inputKeyMaterial: SymmetricKey
    ) -> SymmetricKey {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKeyMaterial,
            info: Data(("no.paeonia.p1." + scope + "." + epoch.encryptionID).utf8),
            outputByteCount: 32
        )
    }
}
