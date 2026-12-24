import CryptoKit
import Foundation

/// The invitation is a bearer credential for the first conversation. Only the
/// public six-character code and invite id belong in the join request. Never
/// put this in the web link, a generic URL router or a synchronized item.
/// Only a fresh random secret becomes a link, so a credential that a typed
/// invitation derived can never be shared as one.
package nonisolated struct PrivatePairingInvitation: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    // Private, so an initializer in another file can't set it to any credential.
    private let stored: InvitationCredential

    package var credential: InvitationCredential { stored }
    package var id: UUID { credential.id }
    package var code: String { credential.code }
    package var expiresAt: Date { credential.expiresAt }
    package var description: String { credential.description }
    package var debugDescription: String { description }

    private init(_ credential: InvitationCredential) { stored = credential }

    package static func issue(id: UUID, code: String, expiresAt: Date, accountHash: String) throws -> Self {
        try Self(.issue(
            id: id, code: code, expiresAt: expiresAt, accountHash: accountHash, secret: SymmetricKey(size: .bits256)
        ))
    }

    package init(url: URL, now: Date = .now) throws {
        let raw = url.absoluteString
        let prefix = "paeonia://connect/"
        let separator = "#pi1."
        guard raw.utf8.count == prefix.utf8.count + 6 + separator.utf8.count + 118,
              raw.hasPrefix(prefix),
              let data = Data(base64Encoded: String(raw.suffix(118))
                .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/") + "=="),
              data.count == 88 else { throw ContentProtectionError.malformed }
        let code = String(raw.dropFirst(prefix.count).prefix(6))
        guard InvitationCredential.valid(code) else { throw ContentProtectionError.malformed }
        self.init(InvitationCredential(
            id: data.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) },
            code: code,
            expiry: data.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 16, as: UInt64.self).bigEndian },
            commitment: data.subdata(in: 24..<56), secret: SymmetricKey(data: data.suffix(32))
        ))
        guard try self.url.absoluteString == raw else { throw ContentProtectionError.malformed }
        guard InvitationCredential.valid(expiry: expiresAt, now: now) else { throw ContentProtectionError.expired }
    }

    package var url: URL {
        get throws {
            var bytes = withUnsafeBytes(of: credential.id.uuid) { Data($0) }
            bytes.append(withUnsafeBytes(of: credential.expiry.bigEndian) { Data($0) })
            bytes.append(credential.commitment)
            bytes.append(credential.secret.encryptionBytes)
            let fragment = bytes.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
            guard let url = URL(string: "paeonia://connect/\(code)#pi1.\(fragment)") else {
                throw ContentProtectionError.malformed
            }
            return url
        }
    }

    package func matches(accountHash: String) -> Bool { credential.matches(accountHash: accountHash) }

    /// The longest sealed preview the server stores, in characters.
    static let previewLimit = 64_000

    /// Seals the inviter's name and photo for the join screen. The key comes from
    /// the link's secret, so only someone holding the link can open it, never the
    /// server. A typed invitation has no secret before its exchange, so it never has one.
    package func sealPreview(_ plaintext: Data) throws -> String {
        let box = try AES.GCM.seal(plaintext, using: credential.previewKey, authenticating: credential.previewContext)
        guard let combined = box.combined else { throw ContentProtectionError.malformed }
        let sealed = "pv1." + combined.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        guard sealed.utf8.count <= Self.previewLimit else { throw ContentProtectionError.malformed }
        return sealed
    }

    /// Opens a preview sealed for this exact link. Anything else fails, including a
    /// preview of another invitation or one the server changed.
    package func openPreview(_ sealed: String) throws -> Data {
        guard sealed.utf8.count <= Self.previewLimit, sealed.hasPrefix("pv1.") else {
            throw ContentProtectionError.malformed
        }
        var text = sealed.dropFirst(4).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.utf8.count % 4) % 4)
        guard let combined = Data(base64Encoded: text) else { throw ContentProtectionError.malformed }
        let box = try AES.GCM.SealedBox(combined: combined)
        return try AES.GCM.open(box, using: credential.previewKey, authenticating: credential.previewContext)
    }
}

/// Authenticates the first proposal of a link or a typed invitation.
package nonisolated struct InvitationCredential: Sendable, CustomStringConvertible, CustomDebugStringConvertible {
    package let id: UUID
    package let code: String
    fileprivate let expiry: UInt64
    fileprivate let commitment: Data
    fileprivate let secret: SymmetricKey

    package var description: String { "<private invite>" }
    package var debugDescription: String { description }
    package var expiresAt: Date { Date(timeIntervalSince1970: TimeInterval(expiry)) }

    package static func issue(
        id: UUID, code: String, expiresAt: Date, accountHash: String, secret: SymmetricKey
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

    fileprivate init(id: UUID, code: String, expiry: UInt64, commitment: Data, secret: SymmetricKey) {
        self.id = id
        self.code = code
        self.expiry = expiry
        self.commitment = commitment
        self.secret = secret
    }

    package func matches(accountHash: String) -> Bool {
        let message = Self.issuer(id: id, code: code, expiry: expiry, hash: accountHash)
        return HMAC<SHA256>.isValidAuthenticationCode(commitment, authenticating: message, using: secret)
    }

    /// Only the recipient proposes. The two domains bind direction, so the
    /// issuer tag in the invitation can never confirm a proposed agreement.
    package func proof(for proposal: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: challenge(proposal), using: secret))
    }

    func authenticates(_ proof: Data, proposal: String) -> Bool {
        HMAC<SHA256>.isValidAuthenticationCode(proof, authenticating: challenge(proposal), using: secret)
    }

    /// Binds the preview to this link: its invite, code, expiry and the inviter's commitment.
    fileprivate var previewContext: Data {
        Data("invite.preview1.\(id.encryptionID).\(code).\(expiry).\(commitment.base64EncodedString())".utf8)
    }

    /// HKDF keeps this key apart from the secret's two HMAC uses, the issuer tag and the join proof.
    fileprivate var previewKey: SymmetricKey {
        HKDF<SHA256>.deriveKey(inputKeyMaterial: secret, info: previewContext, outputByteCount: 32)
    }

    private func challenge(_ proposal: String) -> Data {
        Data("invite.join1.\(id.encryptionID).\(code).\(expiry).\(commitment.base64EncodedString()).\(proposal)".utf8)
    }

    private static func issuer(id: UUID, code: String, expiry: UInt64, hash: String) -> Data {
        Data("invite.share1.\(id.encryptionID).\(code).\(expiry).\(hash)".utf8)
    }

    fileprivate static func valid(_ code: String) -> Bool {
        code.utf8.count == 6 && code.utf8.allSatisfy { "0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8.contains($0) }
    }

    fileprivate static func valid(expiry: Date, now: Date) -> Bool {
        expiry > now && expiry.timeIntervalSince(now) <= 32 * 86_400
    }
}
