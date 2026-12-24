import CryptoKit
import Foundation

/// Wire identifiers use the same lowercase representation in signed transcripts and Convex.
@propertyWrapper
package struct EncryptionID: nonisolated Codable, nonisolated Equatable, Sendable {
    package nonisolated let wrappedValue: UUID

    package nonisolated init(wrappedValue: UUID) {
        self.wrappedValue = wrappedValue
    }

    package nonisolated init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        guard let id = UUID(uuidString: text), text == id.encryptionID else { throw ContentProtectionError.malformed }
        wrappedValue = id
    }

    package nonisolated func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wrappedValue.encryptionID)
    }
}

nonisolated extension String {
    package var transcriptHash: String {
        SHA256.hash(data: Data(utf8)).map { String(format: "%02x", $0) }.joined()
    }

    package func signed(by key: P256.Signing.PrivateKey) throws -> Data {
        try key.signature(for: Data(utf8)).rawRepresentation
    }

    package func verify(signature: Data, key: P256.Signing.PublicKey) throws {
        let proof = try P256.Signing.ECDSASignature(rawRepresentation: signature)
        guard key.isValidSignature(proof, for: Data(utf8)) else { throw ContentProtectionError.invalidSignature }
    }
}

package nonisolated struct InstallationKeys: Codable, Sendable {
    @EncryptionID package var id: UUID
    private let signingBytes: Data
    private let agreementBytes: Data

    package init() {
        _id = EncryptionID(wrappedValue: UUID())
        signingBytes = P256.Signing.PrivateKey().rawRepresentation
        agreementBytes = P256.KeyAgreement.PrivateKey().rawRepresentation
    }

    package var signing: P256.Signing.PrivateKey { get throws { try P256.Signing.PrivateKey(
        rawRepresentation: signingBytes
    ) } }
    package var agreement: P256.KeyAgreement.PrivateKey {
        get throws { try P256.KeyAgreement.PrivateKey(rawRepresentation: agreementBytes) }
    }

    package func proposal(userID: UUID, archiveID: UUID) throws -> EncryptionDevice {
        try EncryptionDevice(
            userID: userID, archiveID: archiveID, id: id,
            signingKey: signing.publicKey.x963Representation,
            agreementKey: agreement.publicKey.x963Representation
        )
    }
}

package nonisolated struct EncryptionDevice: Codable, Equatable, Sendable {
    @EncryptionID package var userID: UUID
    @EncryptionID package var archiveID: UUID
    @EncryptionID package var id: UUID
    package let signingKey: Data
    package let agreementKey: Data
    var certificate: Data?
    package var createdAt: String?
    package var revokedAt: String?

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case archiveID = "archive_id"
        case id, certificate
        case signingKey = "signing_key"
        case agreementKey = "agreement_key"
        case createdAt = "created_at"
        case revokedAt = "revoked_at"
    }

    package var transcript: String {
        [
            "device1", userID.encryptionID, archiveID.encryptionID, id.encryptionID,
            signingKey.base64EncodedString(), agreementKey.base64EncodedString()
        ].joined(separator: ".")
    }

    package func verified(under account: EncryptionAccount, historical: Bool = false) throws -> VerifiedSigner {
        guard let certificate, userID == account.userID, archiveID == account.archiveID else {
            throw ContentProtectionError.wrongContext
        }
        guard historical || (revokedAt == nil && account.supersededAt == nil) else {
            throw ContentProtectionError.revoked
        }
        try transcript.verify(signature: certificate, key: account.signing)
        return try VerifiedSigner(
            author: userID, archive: archiveID, key: P256.Signing.PublicKey(x963Representation: signingKey),
            retired: revokedAt != nil || account.supersededAt != nil
        )
    }

    package var agreement: P256.KeyAgreement.PublicKey {
        get throws { try P256.KeyAgreement.PublicKey(x963Representation: agreementKey) }
    }
}

/// HPKE Auth with a separate device signature on the surrounding protocol record.
/// CryptoKit's P-256 encapsulation is a 65-byte uncompressed point.
nonisolated enum KeyTransfer {
    private static let suite = HPKE.Ciphersuite.P256_SHA256_AES_GCM_256
    private static let info = Data("no.paeonia.key-transfer.v1".utf8)

    static func seal(
        _ data: Data, to recipient: P256.KeyAgreement.PublicKey,
        from sender: P256.KeyAgreement.PrivateKey, context: Data
    ) throws -> Data {
        guard !context.isEmpty else { throw ContentProtectionError.malformed }
        var box = try HPKE.Sender(recipientKey: recipient, ciphersuite: suite, info: info, authenticatedBy: sender)
        let payload = try box.seal(data, authenticating: context)
        return box.encapsulatedKey + payload
    }

    static func open(
        _ packet: Data, using recipient: P256.KeyAgreement.PrivateKey,
        from sender: P256.KeyAgreement.PublicKey, context: Data
    ) throws -> Data {
        guard !context.isEmpty, packet.count >= 81 else { throw ContentProtectionError.malformed }
        var box = try HPKE.Recipient(
            privateKey: recipient, ciphersuite: suite, info: info,
            encapsulatedKey: Data(packet.prefix(65)), authenticatedBy: sender
        )
        return try box.open(Data(packet.dropFirst(65)), authenticating: context)
    }
}
