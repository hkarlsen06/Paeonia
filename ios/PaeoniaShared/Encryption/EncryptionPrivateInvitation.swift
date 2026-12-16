import CryptoKit
import Foundation

/// The invitation is a bearer credential for the first conversation. Only the
/// public six-character code and invite id belong in the join request. Never
/// put this in the web link, a generic URL router or a synchronized item.
nonisolated struct PrivatePairingInvitation: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    let id: UUID
    let code: String
    private let expiry: UInt64
    private let commitment: Data
    private let secret: SymmetricKey

    var description: String { "<private invite>" }
    var debugDescription: String { description }
    var expiresAt: Date { Date(timeIntervalSince1970: TimeInterval(expiry)) }

    static func issue(
        id: UUID, code: String, expiresAt: Date, accountHash: String,
        secret: SymmetricKey = SymmetricKey(size: .bits256)
    ) throws -> Self {
        guard valid(code), valid(expiry: expiresAt, now: .now), accountHash.utf8.count == 64 else {
            throw ContentProtectionError.wrongContext
        }
        guard secret.bitCount == 256 else { throw ContentProtectionError.malformed }
        let expiry = UInt64(expiresAt.timeIntervalSince1970)
        let message = issuer(id: id, code: code, expiry: expiry, hash: accountHash)
        let tag = HMAC<SHA256>.authenticationCode(for: message, using: secret)
        return Self(id: id, code: code, expiry: expiry, commitment: Data(tag), secret: secret)
    }

    init(url: URL, now: Date = .now) throws {
        let raw = url.absoluteString
        let prefix = "paeonia://connect/"
        let separator = "#pi1."
        guard raw.utf8.count == prefix.utf8.count + 6 + separator.utf8.count + 118,
              raw.hasPrefix(prefix),
              let data = Data(base64Encoded: String(raw.suffix(118))
                .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "=="),
              data.count == 88 else { throw ContentProtectionError.malformed }
        let code = String(raw.dropFirst(prefix.count).prefix(6))
        guard Self.valid(code) else { throw ContentProtectionError.malformed }
        self.init(
            id: data.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) },
            code: code,
            expiry: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self).bigEndian },
            commitment: data.subdata(in: 24..<56), secret: SymmetricKey(data: data.suffix(32))
        )
        guard try self.url.absoluteString == raw else { throw ContentProtectionError.malformed }
        guard Self.valid(expiry: expiresAt, now: now) else { throw ContentProtectionError.expired }
    }

    private init(id: UUID, code: String, expiry: UInt64, commitment: Data, secret: SymmetricKey) {
        self.id = id
        self.code = code
        self.expiry = expiry
        self.commitment = commitment
        self.secret = secret
    }

    var url: URL {
        get throws {
            var bytes = withUnsafeBytes(of: id.uuid) { Data($0) }
            bytes.append(withUnsafeBytes(of: expiry.bigEndian) { Data($0) })
            bytes.append(commitment)
            bytes.append(secret.encryptionBytes)
            let fragment = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            guard let url = URL(string: "paeonia://connect/\(code)#pi1.\(fragment)") else {
                throw ContentProtectionError.malformed
            }
            return url
        }
    }

    func matches(accountHash: String) -> Bool {
        let message = Self.issuer(id: id, code: code, expiry: expiry, hash: accountHash)
        return HMAC<SHA256>.isValidAuthenticationCode(commitment, authenticating: message, using: secret)
    }

    /// Only the recipient proposes. The two domains bind direction, so the
    /// issuer tag in the invitation can never confirm a proposed agreement.
    func proof(for proposal: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: challenge(proposal), using: secret))
    }

    func authenticates(_ proof: Data, proposal: String) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: challenge(proposal), using: secret)
    }

    private func challenge(_ proposal: String) -> Data {
        Data("invite.join1.\(id.encryptionID).\(code).\(expiry).\(commitment.base64EncodedString()).\(proposal)".utf8)
    }

    private static func issuer(id: UUID, code: String, expiry: UInt64, hash: String) -> Data {
        Data("invite.share1.\(id.encryptionID).\(code).\(expiry).\(hash)".utf8)
    }

    private static func valid(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { "0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8.contains($0) }
    }

    private static func valid(expiry: Date, now: Date) -> Bool {
        expiry > now && expiry.timeIntervalSince(now) <= 32 * 86_400
    }
}
