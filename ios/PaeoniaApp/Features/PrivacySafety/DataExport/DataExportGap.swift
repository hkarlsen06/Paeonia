import CryptoKit
import Foundation

nonisolated struct DataExportGap {
    enum Reason: String {
        case missingKey = "missing_key"
        case verificationFailed = "verification_failed"
    }

    let field: String
    let reason: Reason

    /// Only wrap an individual open after the row, author and binding have passed scope checks.
    /// Package validation, output errors, revocation and cancellation must still stop the download.
    static func open<Value>(
        _ field: String, missing: (Self) -> Void, _ read: () throws -> Value
    ) throws -> Value? {
        do {
            return try read()
        } catch ContentProtectionError.locked, ContentProtectionError.missingKey, ContentProtectionError.unverified {
            missing(Self(field: field, reason: .missingKey))
        } catch ContentProtectionError.invalidSignature, ContentProtectionError.malformed,
                CryptoKitError.authenticationFailure {
            missing(Self(field: field, reason: .verificationFailed))
        }
        return nil
    }
}
