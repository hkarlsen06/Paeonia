import CryptoKit
import Foundation

/// Only the owner gets evidence of the command that installed the public head.
/// Its backup stays encrypted. No device private key enters a receipt.
package nonisolated struct VaultInstallation: Codable, Sendable {
    package let kind: String
    package let deviceID: UUID
    package let proof: Data
    var previousDeviceID: UUID?
    var previousSignature: Data?
    package var requestHash: String?

    enum CodingKeys: String, CodingKey {
        case kind, proof
        case deviceID = "device_id"
        case previousDeviceID = "previous_device_id"
        case previousSignature = "previous_signature"
        case requestHash = "request_hash"
    }

    /// The immutable local manifest covers Foundation's original UUID
    /// representation. Only the HTTP command uses lowercase identifiers.
    struct Wire: Encodable {
        let evidence: VaultInstallation

        func encode(to encoder: Encoder) throws {
            var result = encoder.container(keyedBy: VaultInstallation.CodingKeys.self)
            try result.encode(evidence.kind, forKey: .kind)
            try result.encode(evidence.deviceID.encryptionID, forKey: .deviceID)
            try result.encode(evidence.proof, forKey: .proof)
            try result.encodeIfPresent(evidence.previousDeviceID?.encryptionID, forKey: .previousDeviceID)
            try result.encodeIfPresent(evidence.previousSignature, forKey: .previousSignature)
            try result.encodeIfPresent(evidence.requestHash, forKey: .requestHash)
        }
    }
}

package nonisolated struct VaultReceipt: Codable, Sendable {
    package let account: EncryptionAccount
    package let device: EncryptionDevice
    package let evidence: VaultInstallation
    /// Supplied only for a signed rotation whose signer is absent from the directory.
    var previousDevice: EncryptionDevice?

    package init(_ command: VaultCreation) {
        account = command.account
        device = command.device
        evidence = VaultInstallation(kind: "create", deviceID: device.id, proof: command.proof)
    }

    package init(_ command: VaultReplacement) {
        account = command.account
        device = command.device
        evidence = VaultInstallation(
            kind: command.authorization.kind, deviceID: device.id, proof: command.proof,
            previousDeviceID: command.authorization.deviceID.flatMap(UUID.init(uuidString:)),
            previousSignature: command.authorization.signature,
            requestHash: command.authorization.requestHash
        )
    }

    package init?(owner: EncryptionPerson) throws {
        guard let evidence = owner.installation, let head = try owner.current() else { return nil }
        self.evidence = evidence
        account = head
        var first = try owner.device(evidence.deviceID)
        first.createdAt = nil
        device = first
        try validate(predecessor: owner.accounts.first { $0.generation == head.generation - 1 }, directory: owner)
    }

    package func validate(predecessor: EncryptionAccount?, directory: EncryptionPerson) throws {
        guard account.userID == directory.userID, account.supersededAt == nil, device.id == evidence.deviceID,
              account.predecessor == (predecessor?.transcript.transcriptHash ?? "-"),
              account.generation == (predecessor?.generation ?? 0) + 1,
              let signature = account.signature, let certificate = device.certificate else {
            throw ContentProtectionError.wrongContext
        }
        guard let backup = account.backup else { throw ContentProtectionError.missingKey }
        try (account.transcript + "." + backup.base64EncodedString()).verify(signature: signature, key: account.signing)
        let current = try device.verified(under: account)
        let signed = [signature.base64EncodedString(), certificate.base64EncodedString()]
        if let predecessor {
            let change = try replacementMessage(predecessor: predecessor, signed: signed, directory: directory)
            try change.verify(signature: evidence.proof, key: current.key)
        } else {
            guard evidence.kind == "create" else { throw ContentProtectionError.wrongContext }
            try (["create1"] + signed).joined(separator: ".").verify(signature: evidence.proof, key: current.key)
        }
    }

    private func replacementMessage(
        predecessor: EncryptionAccount, signed: [String], directory: EncryptionPerson
    ) throws -> String {
        var message = (["replace1", evidence.kind, predecessor.archiveID.encryptionID] + signed).joined(separator: ".")
        switch evidence.kind {
        case "rotate":
            guard let author = evidence.previousDeviceID, let previousSignature = evidence.previousSignature,
                  evidence.requestHash == nil else { throw ContentProtectionError.revoked }
            let oldDevice = try directory.device(author)
            let signer = try oldDevice.verified(under: predecessor, historical: predecessor.supersededAt != nil)
            try message.verify(signature: previousSignature, key: signer.key)
        case "released":
            guard let hash = evidence.requestHash, hash.utf8.count == 64 else {
                throw ContentProtectionError.malformed
            }
            message += "." + hash
        case "abandon":
            guard evidence.requestHash == nil else { throw ContentProtectionError.malformed }
        default: throw ContentProtectionError.wrongContext
        }
        return message
    }

    func republish(to remote: any EncryptionRemote) async throws {
        switch evidence.kind {
        case "create":
            try await remote.create(VaultCreation(account: account, device: device, proof: evidence.proof))
        case "rotate":
            let authorization = VaultReplacement.Authorization(
                kind: "rotate", deviceID: evidence.previousDeviceID?.encryptionID, signature: evidence.previousSignature
            )
            try await remote.replace(VaultReplacement(
                account: account, device: device, proof: evidence.proof, authorization: authorization
            ))
        default:
            // A replacement after loss requires explicit confirmation and proof of the latest archive key.
            throw ContentProtectionError.revoked
        }
    }
}

package nonisolated struct EpochRestoration: Encodable, Sendable {
    /// The persisted receipt uses Foundation's UUID representation. Its digest
    /// must stay stable. Only the signed HTTP request uses lowercase IDs.
    package struct Historical: Encodable, Sendable {
        package let record: RelationshipEpoch

        package func encode(to encoder: Encoder) throws {
            var fields = record
            fields.acceptedBy = nil
            try fields.encode(to: encoder)
            var row = encoder.container(keyedBy: RelationshipEpoch.CodingKeys.self)
            try row.encodeIfPresent(record.acceptedBy?.encryptionID, forKey: .acceptedBy)
        }
    }

    package let history: [Historical]?
    package let epoch: RelationshipEpoch
    @EncryptionID var acceptedBy: UUID
    package let acceptance: Data
    @EncryptionID package var deviceID: UUID
    package let proof: Data

    enum CodingKeys: String, CodingKey {
        case epoch, acceptance, proof, history
        case acceptedBy = "accepted_by"
        case deviceID = "device_id"
    }

    package init(
        _ record: RelationshipEpoch, installation: InstallationKeys, history: [RelationshipEpoch] = []
    ) throws {
        guard let acceptedBy = record.acceptedBy, let acceptance = record.acceptance, record.endedAt == nil else {
            throw ContentProtectionError.unverified
        }
        self.history = history.isEmpty ? nil : history.map(Historical.init)
        var proposal = record
        proposal.acceptedBy = nil
        proposal.acceptance = nil
        epoch = proposal
        _acceptedBy = EncryptionID(wrappedValue: acceptedBy)
        self.acceptance = acceptance
        _deviceID = EncryptionID(wrappedValue: installation.id)
        var fields = [
            "restore1", record.transcript.transcriptHash, acceptedBy.encryptionID,
            acceptance.base64EncodedString(), installation.id.encryptionID
        ]
        if !history.isEmpty {
            fields.append(history.map { epoch in
                let signed = [epoch.transcript.transcriptHash, epoch.signature.base64EncodedString(),
                              epoch.acceptedBy?.encryptionID ?? "-", epoch.acceptance?.base64EncodedString() ?? "-"]
                return (signed + epoch.witnessSignatures).joined(separator: ".")
            }.joined(separator: ".").transcriptHash)
        }
        fields.append(contentsOf: record.witnessSignatures)
        proof = try fields.joined(separator: ".").signed(by: installation.signing)
    }
}
