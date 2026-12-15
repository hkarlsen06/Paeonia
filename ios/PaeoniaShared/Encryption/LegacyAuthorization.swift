import Foundation

nonisolated enum LegacyAuthorization {
    static func proof(_ action: String, encryption: PaeoniaEncryption) throws -> String {
        let identity = try encryption.requireIdentity()
        let revision = String(Int64(Date().timeIntervalSince1970 * 1_000))
        let binding = ContentBinding(
            "legacy_import", object: action, revision: revision,
            audience: identity.coupleID == nil ? .personal : .shared
        )
        let signature = try encryption.sealEphemeral(Data(), for: binding)
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
        return signature
    }
}
