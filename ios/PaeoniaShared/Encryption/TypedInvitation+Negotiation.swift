import CryptoKit
import Foundation
#if os(iOS) || canImport(PaeoniaCPace)
import PaeoniaCPace
#endif

nonisolated extension TypedInvitation {
    /// CPace with explicit peer confirmation. Nothing from this exchange is
    /// reused for content encryption. Only a verified result can provide a
    /// credential for the existing signed invitation proof.
    package struct Negotiation: Sendable {
        package let packet: Data
        package let confirmation: Data?
        private let authenticatedKey: SymmetricKey?

        package init(
            role: Role, context: Data, password: Data, session: Data, randomness: Data,
            peer: Data?, tag: Data?
        ) throws {
            #if os(iOS) || canImport(PaeoniaCPace)
            guard context.count == 32, password.count == 6, session.count == 16, randomness.count == 64,
                  peer == nil || peer?.count == 32, tag == nil || (peer != nil && tag?.count == 64) else {
                throw ContentProtectionError.malformed
            }
            var output = [UInt8](repeating: 0, count: 160)
            defer { output.resetBytes(in: output.indices) }
            let result = paeonia_cpace_v1(
                role.rawValue, Array(context), Array(password), Array(session), Array(randomness),
                peer.map(Array.init), tag.map(Array.init), &output
            )
            guard result == 1 else { throw ContentProtectionError.unverified }
            packet = Data(output[..<32])
            confirmation = peer == nil ? nil : Data(output[32..<96])
            authenticatedKey = tag == nil ? nil : HKDF<SHA256>.deriveKey(
                inputKeyMaterial: SymmetricKey(data: output[96...]), salt: context,
                info: Data("no.paeonia.typed-invitation.1".utf8), outputByteCount: 32
            )
            #else
            // The non-Apple review partner doesn't join via a typed invitation.
            throw ContentProtectionError.unverified
            #endif
        }

        package func credential(
            _ invitation: TypedInvitation, inviter: EncryptionAccount
        ) throws -> InvitationCredential {
            guard let authenticatedKey, invitation.binding.inviter == inviter.userID else {
                throw ContentProtectionError.unverified
            }
            return try InvitationCredential.issue(
                id: invitation.binding.invite, code: invitation.code.locator,
                expiresAt: invitation.binding.expiresAt, accountHash: inviter.transcript.transcriptHash,
                secret: authenticatedKey
            )
        }
    }
}
