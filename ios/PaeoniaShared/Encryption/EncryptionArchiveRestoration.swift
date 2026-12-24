import Foundation

/// A signed suffix for a rewind or, at the device limit, a single confirmed
/// rotation. Only the final account may become active. A missing signer's
/// certificate is evidence for that transition alone.
package nonisolated struct VaultRestoration: Encodable, Sendable {
    struct WireRecord: Encodable {
        let account: EncryptionAccount
        let device: EncryptionDevice
        let evidence: VaultInstallation.Wire
        let previousDevice: EncryptionDevice?

        enum CodingKeys: String, CodingKey {
            case account, device, evidence
            case previousDevice = "previous_device"
        }

        init(_ receipt: VaultReceipt) {
            account = receipt.account
            device = receipt.device
            evidence = .init(evidence: receipt.evidence)
            previousDevice = receipt.previousDevice
        }
    }

    private enum CodingKeys: String, CodingKey { case records, proof }

    package func encode(to encoder: Encoder) throws {
        var object = encoder.container(keyedBy: CodingKeys.self)
        try object.encode(records.map(WireRecord.init), forKey: .records)
        try object.encode(proof, forKey: .proof)
    }

    package let records: [VaultReceipt]
    package let proof: Data

    package init(records: [VaultReceipt], archive: PersonalArchive) throws {
        guard records.last?.account.transcript == archive.account.transcript else {
            throw ContentProtectionError.wrongContext
        }
        self.records = records
        proof = try Self.message(records).signed(by: archive.signing)
    }

    package static func message(_ records: [VaultReceipt]) throws -> String {
        guard (1...32).contains(records.count) else { throw ContentProtectionError.malformed }
        let hashes = try records.map { record -> String in
            let evidence = record.evidence
            guard let signature = record.account.signature, let cert = record.device.certificate else {
                throw ContentProtectionError.malformed
            }
            let signed = [
                record.account.transcript.transcriptHash, signature.base64EncodedString(), cert.base64EncodedString()
            ]
            let fields = [evidence.kind, evidence.proof.base64EncodedString(),
                          evidence.previousDeviceID?.encryptionID ?? "-",
                          evidence.previousSignature?.base64EncodedString() ?? "-", evidence.requestHash ?? "-"]
            let witness = record.previousDevice?.certificate.map { [$0.base64EncodedString()] } ?? []
            return (signed + fields + witness).joined(separator: ".").transcriptHash
        }
        return (["repair1"] + hashes).joined(separator: ".")
    }
}

nonisolated extension EncryptionVault {
    /// Follow the signed predecessor hashes backwards from the pinned head.
    /// A staged but never published command cannot select a head.
    func missingReceipts(
        after profile: EncryptionPerson, to head: EncryptionPin, pins: [EncryptionPin]
    ) throws -> [VaultReceipt] {
        let old = try profile.current()
        let start = old?.generation ?? 0
        guard head.generation > start, head.generation - start <= 32 else { throw ContentProtectionError.revoked }
        var hash = head.accountHash
        var suffix: [VaultReceipt] = []
        for number in stride(from: head.generation, to: start, by: -1) {
            guard let saved = try receipt(hash), saved.account.generation == number,
                  saved.account.transcript.transcriptHash == hash, saved.device.revokedAt == nil,
                  saved.device.createdAt == nil else { throw ContentProtectionError.revoked }
            for pin in pins where pin.generation == number { try pin.checkOwner(saved.account) }
            suffix.append(saved)
            hash = saved.account.predecessor
        }
        guard hash == (old?.transcript.transcriptHash ?? "-") else { throw ContentProtectionError.revoked }
        return try verifiedReceipts(suffix.reversed(), after: old, devices: profile.devices)
    }

    private func verifiedReceipts(
        _ records: [VaultReceipt], after old: EncryptionAccount?, devices: [EncryptionDevice]
    ) throws -> [VaultReceipt] {
        var previous = old
        var known = devices
        var result: [VaultReceipt] = []
        for var saved in records {
            guard saved.previousDevice == nil else { throw ContentProtectionError.wrongContext }
            if let id = saved.evidence.previousDeviceID, !known.contains(where: { $0.id == id }) {
                guard saved.evidence.kind == "rotate", let device = try witness(id) else {
                    throw ContentProtectionError.missingKey
                }
                saved.previousDevice = device
                known.append(device)
            }
            let issuer = EncryptionPerson(userID: user, accounts: [], devices: known)
            guard !known.contains(where: { $0.id == saved.device.id }) else { throw ContentProtectionError.revoked }
            try saved.validate(predecessor: previous, directory: issuer)
            known.append(saved.device)
            previous = saved.account
            result.append(saved)
        }
        return result
    }
}
