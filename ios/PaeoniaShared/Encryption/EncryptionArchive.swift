import CryptoKit
import Foundation

package nonisolated struct EncryptionAccount: Codable, Equatable, Sendable {
    @EncryptionID package var userID: UUID
    @EncryptionID package var archiveID: UUID
    package let generation: Int
    package let predecessor: String
    package let signingKey: Data
    package let agreementKey: Data
    package var backup: Data?
    package var signature: Data?
    package var supersededAt: String?

    package init(
        userID: UUID,
        archiveID: UUID,
        generation: Int,
        predecessor: String,
        signingKey: Data,
        agreementKey: Data,
        backup: Data? = nil,
        signature: Data? = nil,
        supersededAt: String? = nil
    ) {
        _userID = EncryptionID(wrappedValue: userID)
        _archiveID = EncryptionID(wrappedValue: archiveID)
        self.generation = generation
        self.predecessor = predecessor
        self.signingKey = signingKey
        self.agreementKey = agreementKey
        self.backup = backup
        self.signature = signature
        self.supersededAt = supersededAt
    }

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case archiveID = "archive_id"
        case generation, predecessor, backup, signature
        case signingKey = "signing_key"
        case agreementKey = "agreement_key"
        case supersededAt = "superseded_at"
    }

    package var transcript: String {
        [
            "account1", userID.encryptionID, archiveID.encryptionID, String(generation), predecessor,
            signingKey.base64EncodedString(), agreementKey.base64EncodedString()
        ].joined(separator: ".")
    }

    package var signing: P256.Signing.PublicKey {
        get throws { try P256.Signing.PublicKey(x963Representation: signingKey) }
    }
    package var agreement: P256.KeyAgreement.PublicKey {
        get throws { try P256.KeyAgreement.PublicKey(x963Representation: agreementKey) }
    }
}

package nonisolated struct PersonalArchive: Codable, Sendable {
    private struct Past: Codable, Sendable {
        let archiveID: UUID
        let key: Data
        let agreement: Data
    }

    package let account: EncryptionAccount
    private let signingBytes: Data
    private let agreementBytes: Data
    private let keyBytes: Data
    private let prior: [Past]
    package private(set) var released: ReleasedHistory?

    package var key: SymmetricKey { SymmetricKey(data: keyBytes) }
    package var signing: P256.Signing.PrivateKey {
        get throws { try P256.Signing.PrivateKey(rawRepresentation: signingBytes) }
    }
    package var agreement: P256.KeyAgreement.PrivateKey {
        get throws { try P256.KeyAgreement.PrivateKey(rawRepresentation: agreementBytes) }
    }

    package static func fresh(userID: UUID, replacing previous: EncryptionAccount? = nil) throws -> Self {
        guard previous == nil || previous?.userID == userID, (previous?.generation ?? 0) < Int.max else {
            throw ContentProtectionError.wrongContext
        }
        let signing = P256.Signing.PrivateKey()
        let agreement = P256.KeyAgreement.PrivateKey()
        let account = EncryptionAccount(
            userID: userID, archiveID: UUID(), generation: (previous?.generation ?? 0) + 1,
            predecessor: previous?.transcript.transcriptHash ?? "-",
            signingKey: signing.publicKey.x963Representation,
            agreementKey: agreement.publicKey.x963Representation
        )
        return Self(
            account: account, signingBytes: signing.rawRepresentation, agreementBytes: agreement.rawRepresentation,
            keyBytes: SymmetricKey(size: .bits256).encryptionBytes, prior: []
        )
    }

    /// Rotation keeps the ability to read old files, never the ability to sign as an old installation.
    package func rotated(retaining coupleID: UUID? = nil) throws -> Self {
        let next = try Self.fresh(userID: account.userID, replacing: account)
        let old = Past(archiveID: account.archiveID, key: keyBytes, agreement: agreementBytes)
        return Self(
            account: next.account, signingBytes: next.signingBytes, agreementBytes: next.agreementBytes,
            keyBytes: next.keyBytes, prior: prior + [old], released: released?.coupleID == coupleID ? released : nil
        )
    }

    /// Carry only the old decryption keys into a fresh, independently signed
    /// archive. Neither an earlier signing key nor an installation returns.
    func includingEarlier(_ earlier: Self, owner: EncryptionPerson) throws -> Self {
        guard earlier.account.userID == account.userID, owner.userID == account.userID,
              earlier.account.generation < account.generation else { throw ContentProtectionError.wrongContext }
        let entry = Past(archiveID: earlier.account.archiveID, key: earlier.keyBytes, agreement: earlier.agreementBytes)
        var retained = prior
        for item in earlier.prior + [entry] {
            let old = try owner.account(item.archiveID)
            guard old.supersededAt != nil, old.generation <= earlier.account.generation, item.key.count == 32,
                  try P256.KeyAgreement.PrivateKey(rawRepresentation: item.agreement).publicKey.x963Representation
                    == old.agreementKey else { throw ContentProtectionError.wrongContext }
            if let known = retained.first(where: { $0.archiveID == item.archiveID }) {
                guard known.key == item.key, known.agreement == item.agreement else {
                    throw ContentProtectionError.conflictingRevision
                }
            } else {
                retained.append(item)
            }
        }
        return Self(
            account: account, signingBytes: signingBytes, agreementBytes: agreementBytes,
            keyBytes: keyBytes, prior: retained, released: released
        )
    }

    func withReleasedHistory(_ receipt: ReleasedHistory) -> Self {
        var copy = self
        copy.released = receipt
        return copy
    }

    var archiveKeys: [UUID: SymmetricKey] {
        var keys = [account.archiveID: key]
        for past in prior { keys[past.archiveID] = SymmetricKey(data: past.key) }
        return keys
    }

    package func agreement(for id: UUID) throws -> P256.KeyAgreement.PrivateKey {
        if account.archiveID == id { return try agreement }
        guard let bytes = prior.first(where: { $0.archiveID == id })?.agreement else {
            throw ContentProtectionError.missingKey
        }
        return try P256.KeyAgreement.PrivateKey(rawRepresentation: bytes)
    }

    func certify(_ installation: InstallationKeys) throws -> EncryptionDevice {
        var device = try installation.proposal(userID: account.userID, archiveID: account.archiveID)
        device.certificate = try device.transcript.signed(by: signing)
        return device
    }

    package func backup(using secret: SymmetricKey) throws -> EncryptionAccount {
        guard secret.bitCount == 256 else { throw ContentProtectionError.malformed }
        var record = account
        let aad = Data(record.transcript.utf8)
        let sealed = try AES.GCM.seal(JSONEncoder().encode(self), using: secret, authenticating: aad)
        guard let combined = sealed.combined else { throw ContentProtectionError.malformed }
        record.backup = combined
        record.signature = try (record.transcript + "." + combined.base64EncodedString()).signed(by: signing)
        return record
    }

    package static func recover(_ record: EncryptionAccount, userID: UUID, secret: SymmetricKey) throws -> Self {
        guard record.userID == userID, record.supersededAt == nil, record.generation > 0,
              let backup = record.backup, let signature = record.signature, secret.bitCount == 256 else {
            throw ContentProtectionError.wrongContext
        }
        let message = record.transcript + "." + backup.base64EncodedString()
        try message.verify(signature: signature, key: record.signing)
        let payload = try AES.GCM.open(
            AES.GCM.SealedBox(combined: backup), using: secret, authenticating: Data(record.transcript.utf8)
        )
        let restored = try JSONDecoder().decode(Self.self, from: payload)
        guard restored.account.transcript == record.transcript, restored.key.bitCount == 256,
              try restored.signing.publicKey.x963Representation == record.signingKey,
              try restored.agreement.publicKey.x963Representation == record.agreementKey else {
            throw ContentProtectionError.wrongContext
        }
        return restored
    }
}
