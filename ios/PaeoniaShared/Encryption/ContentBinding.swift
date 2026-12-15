import CryptoKit
import Foundation

nonisolated enum ContentProtectionError: Error, Equatable, Sendable {
    case locked
    case missingKey
    case unverified
    case malformed
    case wrongContext
    case invalidSignature
    case conflictingRevision
    case revoked
    case staleRevision
    case expired
}

nonisolated enum ContentAudience: String, Sendable, Codable {
    case personal = "p"
    case shared = "s"
    case gated = "g"
}

nonisolated struct ContentBinding: Sendable, Equatable {
    let kind: String
    let object: String
    let revision: String
    let audience: ContentAudience

    init(_ kind: String, object: String, revision: String, audience: ContentAudience = .shared) {
        self.kind = kind.lowercased()
        self.object = object.lowercased()
        self.revision = revision.lowercased()
        self.audience = audience
    }

    func validate() throws {
        for token in [kind, object, revision] {
            guard (1...160).contains(token.utf8.count), token.utf8.allSatisfy(Self.isValid) else {
                throw ContentProtectionError.malformed
            }
        }
    }

    private static func isValid(_ byte: UInt8) -> Bool {
        switch byte {
        case 48...57, 97...122, 45, 58, 95: true
        default: false
        }
    }
}

nonisolated struct EncryptionIdentity: Sendable, Equatable {
    let userID: UUID
    let deviceID: UUID
    let coupleID: UUID?
    let partnerID: UUID?
    let epochID: UUID?
}

nonisolated struct SealedContentHeader: Sendable, Equatable {
    let author: UUID
    let couple: UUID?
    let epoch: UUID?
    let device: UUID
    let archive: UUID
    let binding: ContentBinding
    /// An imported legacy value has no cryptographic proof of historical authorship.
    let imported: Bool

    init(identity: EncryptionIdentity, archive: UUID, binding: ContentBinding, imported: Bool = false) throws {
        try binding.validate()
        self.imported = imported
        author = identity.userID
        device = identity.deviceID
        self.archive = archive
        self.binding = binding
        let personal = binding.audience == .personal
        couple = personal ? nil : identity.coupleID
        epoch = personal ? nil : identity.epochID
        guard personal || (couple != nil && epoch != nil) else { throw ContentProtectionError.unverified }
    }

    init(fields: [Substring]) throws {
        guard fields.count == 12, fields[0] == "p1" else { throw ContentProtectionError.malformed }
        imported = fields[1].hasPrefix("i")
        guard let audience = ContentAudience(rawValue: String(fields[1].dropFirst(imported ? 1 : 0))) else {
            throw ContentProtectionError.malformed
        }
        author = try Self.id(fields[2])
        if audience == .personal {
            guard fields[3] == "-", fields[4] == "-", fields[11] == "-" else {
                throw ContentProtectionError.wrongContext
            }
            couple = nil
            epoch = nil
        } else {
            couple = try Self.id(fields[3])
            epoch = try Self.id(fields[4])
        }
        device = try Self.id(fields[5])
        archive = try Self.id(fields[6])
        binding = ContentBinding(
            String(fields[7]), object: String(fields[8]), revision: String(fields[9]), audience: audience
        )
        try binding.validate()
        guard fields.prefix(10).joined(separator: ".") == encoded else { throw ContentProtectionError.malformed }
    }

    private static func id(_ field: Substring) throws -> UUID {
        guard let value = UUID(uuidString: String(field)) else { throw ContentProtectionError.malformed }
        return value
    }

    var encoded: String {
        [
            "p1", (imported ? "i" : "") + binding.audience.rawValue, author.encryptionID, couple?.encryptionID ?? "-",
            epoch?.encryptionID ?? "-", device.encryptionID, archive.encryptionID,
            binding.kind, binding.object, binding.revision
        ].joined(separator: ".")
    }
}

nonisolated extension UUID {
    var encryptionID: String { uuidString.lowercased() }
}

nonisolated extension Data {
    init(strictBase64 string: String, count: Int? = nil) throws {
        guard let bytes = Data(base64Encoded: string), count == nil || count == bytes.count,
              bytes.base64EncodedString() == string else {
            throw ContentProtectionError.malformed
        }
        self = bytes
    }
}

nonisolated extension SymmetricKey {
    var encryptionBytes: Data { withUnsafeBytes { Data($0) } }
}
