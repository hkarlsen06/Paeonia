import Foundation

nonisolated extension EncryptionPerson {
    /// Detached certificates are evidence for a signed agreement only. They
    /// never join the list of devices trusted for content, calls or enrollment.
    package func signer(of id: UUID, evidence: EncryptionDevice?) throws -> EncryptionDevice {
        if let registered = devices.first(where: { $0.id == id }) {
            guard registered.userID == userID, evidence == nil || evidence?.transcript == registered.transcript else {
                throw ContentProtectionError.wrongContext
            }
            return registered
        }
        guard let evidence, evidence.userID == userID, evidence.id == id,
              evidence.createdAt == nil, evidence.revokedAt == nil else {
            throw ContentProtectionError.missingKey
        }
        return evidence
    }
}

nonisolated extension RelationshipEpoch {
    var witnessSignatures: [String] {
        guard senderEvidence != nil || acceptanceEvidence != nil else { return [] }
        return [senderEvidence, acceptanceEvidence].map { $0?.certificate?.base64EncodedString() ?? "-" }
    }
}

nonisolated extension EncryptionVault {
    /// Device IDs are unique. Re-enrollment after a rewind can yield a different
    /// valid signature over the same public keys. Keep the first verified one.
    func keepWitness(_ device: EncryptionDevice, synchronize: Bool) throws {
        guard device.certificate != nil else { throw ContentProtectionError.missingKey }
        var copy = device
        copy.revokedAt = nil
        copy.createdAt = nil
        let name = "witness." + device.id.encryptionID
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        for sync in synchronize ? [false, true] : [false] {
            if let data = try item(name, sync: sync) {
                let old = try JSONDecoder().decode(EncryptionDevice.self, from: data)
                guard old.transcript == copy.transcript else { throw ContentProtectionError.conflictingRevision }
            } else {
                try put(encoder.encode(copy), at: name, sync: sync)
            }
        }
    }

    func witness(_ id: UUID) throws -> EncryptionDevice? {
        let key = "witness." + id.encryptionID
        guard let bytes = try item(key) ?? item(key, sync: true) else { return nil }
        let cert = try JSONDecoder().decode(EncryptionDevice.self, from: bytes)
        guard cert.id == id, cert.revokedAt == nil, cert.createdAt == nil, cert.certificate != nil else {
            throw ContentProtectionError.wrongContext
        }
        return cert
    }

    func synchronizeWitness(_ id: UUID?) throws {
        if let id, let cert = try witness(id) { try keepWitness(cert, synchronize: true) }
    }

    package func remember(_ epoch: RelationshipEpoch, in directory: EncryptionDirectory, synchronize: Bool) throws {
        guard let partner = directory.partner else { throw ContentProtectionError.unverified }
        let own = epoch.creatorID == user
        let creator = own ? directory.account : partner
        let recipient = own ? partner : directory.account
        let author = try creator.signer(of: epoch.senderDeviceID, evidence: epoch.senderEvidence)
        try keepWitness(author, synchronize: synchronize)
        if let id = epoch.acceptedBy {
            let peer = try recipient.signer(of: id, evidence: epoch.acceptanceEvidence)
            try keepWitness(peer, synchronize: synchronize)
        }
        var original = epoch
        original.senderEvidence = nil
        original.acceptanceEvidence = nil
        try remember(original, synchronize: synchronize)
    }

    /// A repair may have to cross a proposal retired before the other
    /// person accepted it. The current check already binds this prefix by
    /// hash. Keep only signed public records, with no trust pin or key.
    func rememberPredecessors(in directory: EncryptionDirectory, synchronize: Bool) throws {
        guard let peer = directory.partner else { throw ContentProtectionError.unverified }
        for var prior in directory.epochs.suffix(33) where prior.endedAt != nil {
            let own = prior.creatorID == user
            try prior.verify(
                creator: own ? directory.account : peer,
                recipient: own ? peer : directory.account, historical: true
            )
            prior.endedAt = nil
            try remember(prior, in: directory, synchronize: synchronize)
        }
    }

    func supplyWitnesses(
        for epoch: inout RelationshipEpoch, creator: EncryptionPerson, recipient: EncryptionPerson
    ) throws {
        if !creator.devices.contains(where: { $0.id == epoch.senderDeviceID }) {
            epoch.senderEvidence = try witness(epoch.senderDeviceID)
        }
        if let id = epoch.acceptedBy, !recipient.devices.contains(where: { $0.id == id }) {
            epoch.acceptanceEvidence = try witness(id)
        }
    }
}
