import CryptoKit
import Foundation

nonisolated extension EncryptionVault {
    private struct Manifest: Codable, Equatable {
        let digest: Data
        let count: Int
    }

    private static let chunkSize = 1_920
    private static let maximumSize = 262_144

    /// A device receiving the rollback pin may need to reconstruct the
    /// public chain. Only signed records and the encrypted backup follow
    /// the pin. The new secret and the installation keys stay local.
    func recordReplacement(_ receipt: VaultReceipt) throws {
        let pin = EncryptionPin(owner: receipt.account)
        try record(pin, synchronize: false)
        try synchronizeWitness(receipt.evidence.previousDeviceID)
        try remember(receipt, synchronize: true)
        try record(pin, synchronize: true)
    }

    package func remember(_ receipt: VaultReceipt, synchronize: Bool) throws {
        try remember(receipt, name: "account." + receipt.account.transcript.transcriptHash, synchronize: synchronize)
    }

    package func remember(_ epoch: RelationshipEpoch, synchronize: Bool) throws {
        let prefix = epoch.acceptedBy == nil ? "proposal." : "accepted."
        try remember(epoch, name: prefix + epoch.transcript.transcriptHash, synchronize: synchronize)
    }

    package func receipt(_ hash: String) throws -> VaultReceipt? {
        try load("account." + hash)
    }

    func savedEpoch(_ hash: String, accepted: Bool) throws -> RelationshipEpoch? {
        try load((accepted ? "accepted." : "proposal.") + hash)
    }

    func synchronizeReceipts(_ pins: [EncryptionPin]) throws {
        for hash in Set(pins.map(\.accountHash)) {
            if let receipt = try receipt(hash) {
                try synchronizeWitness(receipt.evidence.previousDeviceID)
                try remember(receipt, synchronize: true)
            }
        }
        for hash in Set(pins.filter { !$0.ended }.compactMap(\.epochHash)) {
            if let epoch = try savedEpoch(hash, accepted: true) ?? savedEpoch(hash, accepted: false) {
                try synchronizeWitness(epoch.senderDeviceID)
                try synchronizeWitness(epoch.acceptedBy)
                try remember(epoch, synchronize: true)
            }
        }
    }

    /// The immutable manifest is written last. A partially synchronized record
    /// never authorizes a repair. The pin itself is a separate, stronger guard.
    private func remember(_ value: some Encodable, name: String, synchronize: Bool) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(value)
        guard !data.isEmpty, data.count <= Self.maximumSize else { throw ContentProtectionError.malformed }
        let manifest = try encoder.encode(Manifest(digest: Data(SHA256.hash(data: data)), count: data.count))
        for sync in synchronize ? [false, true] : [false] {
            let key = "receipt." + name
            if let existing = try item(key, sync: sync) {
                guard existing == manifest else { throw ContentProtectionError.conflictingRevision }
                continue
            }
            for offset in stride(from: 0, to: data.count, by: Self.chunkSize) {
                let chunk = data.subdata(in: offset..<min(offset + Self.chunkSize, data.count))
                try put(chunk, at: key + "." + String(offset), sync: sync)
            }
            try put(manifest, at: key, sync: sync)
        }
    }

    private func load<T: Decodable>(_ name: String) throws -> T? {
        let key = "receipt." + name
        for sync in [false, true] {
            guard let data = try item(key, sync: sync) else { continue }
            let manifest = try JSONDecoder().decode(Manifest.self, from: data)
            guard (1...Self.maximumSize).contains(manifest.count) else { throw ContentProtectionError.malformed }
            var bytes = Data()
            for offset in stride(from: 0, to: manifest.count, by: Self.chunkSize) {
                guard let part = try item(key + "." + String(offset), sync: sync),
                      part.count == min(Self.chunkSize, manifest.count - offset) else {
                    throw ContentProtectionError.missingKey
                }
                bytes.append(part)
            }
            guard Data(SHA256.hash(data: bytes)) == manifest.digest else {
                throw ContentProtectionError.invalidSignature
            }
            return try JSONDecoder().decode(T.self, from: bytes)
        }
        return nil
    }
}
