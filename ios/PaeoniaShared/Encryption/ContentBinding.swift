import CryptoKit
import Foundation

package nonisolated enum ContentProtectionError: Error, Equatable, Sendable {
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

package nonisolated enum ContentAudience: String, Sendable, Codable {
    case personal = "p"
    case shared = "s"
    case gated = "g"
}

package nonisolated struct ContentBinding: Sendable, Equatable {
    package let kind: String
    package let object: String
    package let revision: String
    package let audience: ContentAudience

    package init(_ kind: String, object: String, revision: String, audience: ContentAudience = .shared) {
        self.kind = kind.lowercased()
        self.object = object.lowercased()
        self.revision = revision.lowercased()
        self.audience = audience
    }

    package func validate() throws {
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

package nonisolated struct EncryptionIdentity: Sendable, Equatable {
    package let userID: UUID
    package let deviceID: UUID
    package let coupleID: UUID?
    package let partnerID: UUID?
    package let epochID: UUID?

    package init(userID: UUID, deviceID: UUID, coupleID: UUID?, partnerID: UUID?, epochID: UUID?) {
        self.userID = userID
        self.deviceID = deviceID
        self.coupleID = coupleID
        self.partnerID = partnerID
        self.epochID = epochID
    }
}

package nonisolated struct SealedContentHeader: Sendable, Equatable {
    package let author: UUID
    package let couple: UUID?
    package let epoch: UUID?
    package let device: UUID
    package let archive: UUID
    package let binding: ContentBinding

    package init(identity: EncryptionIdentity, archive: UUID, binding: ContentBinding) throws {
        try binding.validate()
        author = identity.userID
        device = identity.deviceID
        self.archive = archive
        self.binding = binding
        let personal = binding.audience == .personal
        couple = personal ? nil : identity.coupleID
        epoch = personal ? nil : identity.epochID
        guard personal || (couple != nil && epoch != nil) else { throw ContentProtectionError.unverified }
    }

    package init(fields: [Substring]) throws {
        guard fields.count == 12, fields[0] == "p1" else { throw ContentProtectionError.malformed }
        guard let audience = ContentAudience(rawValue: String(fields[1])) else {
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

    package var encoded: String {
        [
            "p1", binding.audience.rawValue, author.encryptionID, couple?.encryptionID ?? "-",
            epoch?.encryptionID ?? "-", device.encryptionID, archive.encryptionID,
            binding.kind, binding.object, binding.revision
        ].joined(separator: ".")
    }
}

nonisolated extension UUID {
    package var encryptionID: String { uuidString.lowercased() }
}

nonisolated extension Data {
    package init(strictBase64 string: String, count: Int? = nil) throws {
        guard let bytes = Data(base64Encoded: string), count == nil || count == bytes.count,
              bytes.base64EncodedString() == string else {
            throw ContentProtectionError.malformed
        }
        self = bytes
    }
}

nonisolated extension SymmetricKey {
    package var encryptionBytes: Data { withUnsafeBytes { Data($0) } }
}
