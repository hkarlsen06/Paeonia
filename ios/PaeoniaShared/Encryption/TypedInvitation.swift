import CryptoKit
import Foundation

/// The first group is a public locator. The other stays in the editor and
/// device-only Keychain. Neither a lookup nor a receipt contains that group.
nonisolated struct TypedInvitation: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    struct Code: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)
        let locator: String
        fileprivate let password: String

        init(_ normalized: String) throws {
            guard normalized.utf8.count == 12, normalized.utf8.allSatisfy(Self.alphabet.contains) else {
                throw ContentProtectionError.malformed
            }
            locator = String(normalized.prefix(6))
            password = String(normalized.suffix(6))
        }

        static func issue(for locator: String) throws -> Self {
            let bytes = (0..<6).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] }
            guard let secret = String(bytes: bytes, encoding: .ascii) else { throw ContentProtectionError.malformed }
            return try Self(locator + secret)
        }

        var display: String { locator + " " + password }
        var description: String { "<private code>" }
        var debugDescription: String { description }

        func check() throws {
            guard locator.utf8.count == 6, password.count == 6,
                  locator.utf8.allSatisfy(Self.alphabet.contains),
                  password.utf8.allSatisfy(Self.alphabet.contains) else {
                throw ContentProtectionError.malformed
            }
        }
    }

    func exchange(context: Data, session: Data, peer: Data? = nil, tag: Data? = nil) throws -> Negotiation {
        try code.check()
        return try Negotiation(
            role: binding.role, context: context, password: Data(code.password.utf8),
            session: session, randomness: randomness, peer: peer, tag: tag
        )
    }

    enum Role: UInt8, Codable { case joiner = 0, inviter = 1 }

    struct Registration: Decodable, Sendable {
        @EncryptionID var id: UUID
        let locator: String
    }

    struct RegistrationRequest: Encodable, Sendable {
        @EncryptionID var inviteID: UUID
        @EncryptionID var deviceID: UUID
        let signature: Data

        enum CodingKeys: String, CodingKey { case inviteID = "invite_id", deviceID = "device_id", signature }
    }

    /// This entire record is untrusted. The service cannot provide the
    /// password or decide that a comparison succeeded.
    struct Route: Codable, Sendable {
        @EncryptionID var id: UUID
        @EncryptionID var inviterDeviceID: UUID
        var joinerDeviceID: UUID?
        var offer: Data?
        var reply: Data?
        var confirmation: Data?
        var failed: Bool?

        enum CodingKeys: String, CodingKey {
            case id, inviterDeviceID = "inviter_device_id", joinerDeviceID = "joiner_device_id"
            case offer, reply, confirmation, failed
        }
    }

    struct Message: Codable, Sendable, Equatable {
        enum Step: String, Codable { case offer, reply, confirmation, fail }
        @EncryptionID var coupleID: UUID
        @EncryptionID var inviteID: UUID
        @EncryptionID var id: UUID
        @EncryptionID var deviceID: UUID
        let step: Step
        let packet: String
        var signature: Data

        enum CodingKeys: String, CodingKey {
            case coupleID = "couple_id", inviteID = "invite_id", deviceID = "device_id"
            case id, step, packet, signature
        }

        var transcript: String {
            ["typed-exchange1", coupleID.encryptionID, inviteID.encryptionID, id.encryptionID,
             deviceID.encryptionID, step.rawValue, packet].joined(separator: ".")
        }
    }

    struct Binding: Codable, Equatable, Sendable {
        let invite: UUID
        let slot: UUID
        let inviter: UUID
        let device: UUID
        let accountHash: String
        let role: Role
        let expires: UInt64

        init(
            _ preview: EncryptionInvitationStore.Preview, slot: UUID,
            device: UUID, ownerHash: String, role: Role
        ) throws {
            let duration = preview.expiresAt.timeIntervalSinceNow
            guard duration > 0, duration < 32 * 86_400, ownerHash.utf8.count == 64 else {
                throw ContentProtectionError.expired
            }
            invite = preview.id
            self.slot = slot
            inviter = preview.inviterID
            self.device = device
            accountHash = ownerHash
            self.role = role
            expires = UInt64(preview.expiresAt.timeIntervalSince1970)
        }

        var expiresAt: Date { Date(timeIntervalSince1970: TimeInterval(expires)) }
    }

    let code: Code
    let binding: Binding
    let instance: UUID
    let session: Data
    let randomness: Data
    let retireAt: Date

    init(code: Code, binding: Binding) {
        self.code = code
        self.binding = binding
        instance = UUID()
        session = SymmetricKey(size: .bits128).encryptionBytes
        randomness = SymmetricKey(size: .init(bitCount: 512)).encryptionBytes
        retireAt = Date.now.addingTimeInterval(32 * 86_400)
    }

    var description: String { "<typed invitation>" }
    var debugDescription: String { description }
}

nonisolated protocol TypedInvitationRelay: Sendable {
    var invitationOrigin: String { get }
    func exchange(_ message: TypedInvitation.Message) async throws
}
