import CryptoKit
import Foundation

/// The clear header authenticates the field as well as the row. Every encrypted value
/// has its own key. Removing shared history therefore leaves the author's copy readable.
package nonisolated struct ContentCipher: Sendable {
    package let header: SealedContentHeader
    let ownerWrap: Data
    let sharedWrap: Data?
    package let payload: Data
    package let signature: Data
    private let signedBytes: Data

    private static let maximumBytes = 16 * 1_024 * 1_024

    /// The 12 short ASCII fields occupy at most 836 bytes. Locate just
    /// those separators, even when the body is a multi-megabyte drawing.
    private static func prefix(_ wire: String) throws -> (fields: [Substring], start: String.Index) {
        let bytes = wire.utf8
        guard bytes.count <= maximumBytes else { throw ContentProtectionError.malformed }
        var prefix = bytes.prefix(1_024)
        for _ in 0..<12 {
            guard let separator = prefix.firstIndex(of: 46) else { throw ContentProtectionError.malformed }
            prefix = prefix[prefix.index(after: separator)...]
        }
        let end = bytes.index(before: prefix.startIndex)
        let fields = wire[..<end].split(separator: ".", omittingEmptySubsequences: false)
        return (fields, prefix.startIndex)
    }

    /// Select a decoder only. Access requires verification of the whole envelope.
    package static func inspect(_ wire: String) throws -> SealedContentHeader {
        try SealedContentHeader(fields: prefix(wire).fields)
    }

    package init(_ wire: String) throws {
        let (fields, start) = try Self.prefix(wire)
        header = try SealedContentHeader(fields: fields)
        ownerWrap = try Data(strictBase64: String(fields[10]), count: 60)
        sharedWrap = try header.epoch.map { _ in try Data(strictBase64: String(fields[11]), count: 60) }
        let bytes = wire.utf8
        guard let end = bytes.index(bytes.endIndex, offsetBy: -89, limitedBy: start),
              end > start, bytes[end] == 46 else { throw ContentProtectionError.malformed }
        guard let encodedSignature = String(bytes: bytes.suffix(88), encoding: .utf8) else {
            throw ContentProtectionError.malformed
        }
        signature = try Data(strictBase64: encodedSignature, count: 64)
        let encoded = Data(bytes[start..<end])
        guard let body = Data(base64Encoded: encoded), body.count >= 28, body.base64EncodedData() == encoded else {
            throw ContentProtectionError.malformed
        }
        payload = body
        signedBytes = Data(bytes[..<end])
    }

    package static func seal(
        _ data: Data, header: SealedContentHeader, using keys: EncryptionSession
    ) throws -> String {
        let key = SymmetricKey(size: .bits256)
        let context = header.encoded
        let owner = try encrypted(key.encryptionBytes, key: keys.archiveKey, aad: context + ".owner")
        var shared = "-"
        if header.epoch != nil {
            let wrappingKey = try keys.wrappingKey(for: header)
            shared = try encrypted(key.encryptionBytes, key: wrappingKey, aad: context + ".shared")
        }
        let body = try encrypted(data, key: key, aad: context + ".body")
        let signed = [context, owner, shared, body].joined(separator: ".")
        guard signed.utf8.count + 89 <= maximumBytes else { throw ContentProtectionError.malformed }
        let signature = try keys.signingKey.signature(for: Data(signed.utf8))
        return signed + "." + signature.rawRepresentation.base64EncodedString()
    }

    /// The network and live decoders never use an archive from an ended relationship.
    package func open(using keys: EncryptionSession) throws -> Data {
        if let couple = header.couple, couple != keys.identity.coupleID { throw ContentProtectionError.wrongContext }
        try verify(using: keys)
        if let own = authorArchive(in: keys) {
            return try plaintext(wrapped: ownerWrap, with: own, role: "owner")
        }
        if header.binding.audience == .personal, header.author == keys.identity.userID {
            throw ContentProtectionError.missingKey
        }
        return try openSharedWrap(using: keys)
    }

    /// Author exports survive separation. Partner assistance restores only
    /// shared items within the verified couple, never the lost author key.
    package func openForExport(using keys: EncryptionSession, requester: UUID) throws -> Data {
        guard keys.identity.userID == requester, header.author == requester || header.binding.audience == .shared else {
            throw ContentProtectionError.wrongContext
        }
        try verify(using: keys)
        if let own = authorArchive(in: keys) {
            return try plaintext(wrapped: ownerWrap, with: own, role: "owner")
        }
        guard header.couple != nil, header.couple == keys.identity.coupleID,
              header.binding.audience == .shared || keys.releasedItems[header.encoded.transcriptHash] != nil else {
            throw ContentProtectionError.missingKey
        }
        return try openSharedWrap(using: keys)
    }

    private func authorArchive(in keys: EncryptionSession) -> SymmetricKey? {
        header.author == keys.identity.userID ? keys.archives[header.archive] : nil
    }

    package func delivered(using keys: EncryptionSession) throws -> Data {
        try verify(using: keys)
        return try openSharedWrap(using: keys)
    }

    private func openSharedWrap(using keys: EncryptionSession) throws -> Data {
        guard header.couple == keys.identity.coupleID, header.epoch != nil, let sharedWrap,
              header.author == keys.identity.partnerID || header.author == keys.identity.userID else {
            throw ContentProtectionError.wrongContext
        }
        return try plaintext(wrapped: sharedWrap, with: keys.wrappingKey(for: header), role: "shared")
    }

    private func plaintext(wrapped: Data, with wrappingKey: SymmetricKey, role: String) throws -> Data {
        let context = header.encoded
        let key = try decrypted(wrapped, key: wrappingKey, aad: context + "." + role)
        guard key.count == 32 else { throw ContentProtectionError.malformed }
        return try decrypted(payload, key: SymmetricKey(data: key), aad: context + ".body")
    }

    package func verify(using keys: EncryptionSession) throws {
        guard let signer = keys.signers[header.device] else { throw ContentProtectionError.unverified }
        guard signer.author == header.author, signer.archive == header.archive else {
            throw ContentProtectionError.wrongContext
        }
        let signature = try P256.Signing.ECDSASignature(rawRepresentation: signature)
        guard signer.key.isValidSignature(signature, for: signedBytes) else {
            throw ContentProtectionError.invalidSignature
        }
    }

    private static func encrypted(_ data: Data, key: SymmetricKey, aad: String) throws -> String {
        guard let box = try AES.GCM.seal(data, using: key, authenticating: Data(aad.utf8)).combined else {
            throw ContentProtectionError.malformed
        }
        return box.base64EncodedString()
    }

    private func decrypted(_ data: Data, key: SymmetricKey, aad: String) throws -> Data {
        try AES.GCM.open(AES.GCM.SealedBox(combined: data), using: key, authenticating: Data(aad.utf8))
    }
}
