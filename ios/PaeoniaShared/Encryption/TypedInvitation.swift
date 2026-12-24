import CryptoKit
import Foundation

/// The first group is a public locator. The other stays in the editor and
/// device-only Keychain. Neither a lookup nor a receipt contains that group.
package nonisolated struct TypedInvitation: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    package struct Code: Codable, Sendable, CustomStringConvertible, CustomDebugStringConvertible {
        private static let alphabet = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)
        package let locator: String
        fileprivate let password: String

        package init(_ normalized: String) throws {
            guard normalized.utf8.count == 12, normalized.utf8.allSatisfy(Self.alphabet.contains) else {
                throw ContentProtectionError.malformed
            }
            locator = String(normalized.prefix(6))
            password = String(normalized.suffix(6))
        }

        package static func issue(for locator: String) throws -> Self {
            let bytes = (0..<6).map { _ in alphabet[Int.random(in: 0..<alphabet.count)] }
            guard let secret = String(bytes: bytes, encoding: .ascii) else { throw ContentProtectionError.malformed }
            return try Self(locator + secret)
        }

        package var display: String { locator + " " + password }
        package var description: String { "<private code>" }
        package var debugDescription: String { description }

        package func check() throws {
            guard locator.utf8.count == 6, password.count == 6,
                  locator.utf8.allSatisfy(Self.alphabet.contains),
                  password.utf8.allSatisfy(Self.alphabet.contains) else {
                throw ContentProtectionError.malformed
            }
        }
    }

    package func exchange(context: Data, session: Data, peer: Data? = nil, tag: Data? = nil) throws -> Negotiation {
        try code.check()
        return try Negotiation(
            role: binding.role, context: context, password: Data(code.password.utf8),
            session: session, randomness: randomness, peer: peer, tag: tag
        )
    }

    package enum Role: UInt8, Codable { case joiner = 0, inviter = 1 }

    package struct Registration: Decodable, Sendable {
        @EncryptionID package var id: UUID
        package let locator: String
    }

    package struct RegistrationRequest: Encodable, Sendable {
        @EncryptionID package var inviteID: UUID
        @EncryptionID package var deviceID: UUID
        package let signature: Data

        enum CodingKeys: String, CodingKey { case inviteID = "invite_id", deviceID = "device_id", signature }
    }

    /// This entire record is untrusted. The service cannot provide the
    /// password or decide that a comparison succeeded.
    package struct Route: Codable, Sendable {
        @EncryptionID package var id: UUID
        @EncryptionID var inviterDeviceID: UUID
        var joinerDeviceID: UUID?
        package var offer: Data?
        package var reply: Data?
        package var confirmation: Data?
        package var failed: Bool?

        enum CodingKeys: String, CodingKey {
            case id, inviterDeviceID = "inviter_device_id", joinerDeviceID = "joiner_device_id"
            case offer, reply, confirmation, failed
        }
    }

    package struct Message: Codable, Sendable, Equatable {
        package enum Step: String, Codable { case offer, reply, confirmation, fail }
        @EncryptionID package var coupleID: UUID
        @EncryptionID package var inviteID: UUID
        @EncryptionID package var id: UUID
        @EncryptionID package var deviceID: UUID
        package let step: Step
        package let packet: String
        package var signature: Data

        package init(
            coupleID: UUID,
            inviteID: UUID,
            id: UUID,
            deviceID: UUID,
            step: Step,
            packet: String,
            signature: Data
        ) {
            _coupleID = EncryptionID(wrappedValue: coupleID)
            _inviteID = EncryptionID(wrappedValue: inviteID)
            _id = EncryptionID(wrappedValue: id)
            _deviceID = EncryptionID(wrappedValue: deviceID)
            self.step = step
            self.packet = packet
            self.signature = signature
        }

        enum CodingKeys: String, CodingKey {
            case coupleID = "couple_id", inviteID = "invite_id", deviceID = "device_id"
            case id, step, packet, signature
        }

        package var transcript: String {
            ["typed-exchange1", coupleID.encryptionID, inviteID.encryptionID, id.encryptionID,
             deviceID.encryptionID, step.rawValue, packet].joined(separator: ".")
        }
    }

    package struct Binding: Codable, Equatable, Sendable {
        package let invite: UUID
        package let slot: UUID
        package let inviter: UUID
        package let device: UUID
        package let accountHash: String
        package let role: Role
        package let expires: UInt64

        package init(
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

        package var expiresAt: Date { Date(timeIntervalSince1970: TimeInterval(expires)) }
    }

    package let code: Code
    package let binding: Binding
    package let instance: UUID
    package let session: Data
    let randomness: Data
    let retireAt: Date

    package init(code: Code, binding: Binding) {
        self.code = code
        self.binding = binding
        instance = UUID()
        session = SymmetricKey(size: .bits128).encryptionBytes
        randomness = SymmetricKey(size: .init(bitCount: 512)).encryptionBytes
        retireAt = Date.now.addingTimeInterval(32 * 86_400)
    }

    package var description: String { "<typed invitation>" }
    package var debugDescription: String { description }
}

package nonisolated protocol TypedInvitationRelay: Sendable {
    var invitationOrigin: String { get }
    func exchange(_ message: TypedInvitation.Message) async throws
}
