import CryptoKit
import Foundation
import Security
import Synchronization

/// Only this installation of the app can use private preferences. No account,
/// device-identity, content or recovery secret is shared with this cache.
nonisolated enum AppPreferenceKey {
    private static let cached = Mutex<SymmetricKey?>(nil)

    static func load(create: Bool) throws -> SymmetricKey {
        try cached.withLock { value in
            if let value { return value }
            let key = try keychainKey(create: create)
            value = key
            return key
        }
    }

    private static func keychainKey(create: Bool) throws -> SymmetricKey {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: "48ZSLD4RMP.no.paeonia.app",
            kSecAttrService as String: "no.paeonia.private-preferences.v1",
            kSecAttrAccount as String: "local",
            kSecAttrSynchronizable as String: false,
        ]
        var read = query
        read[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(read as CFDictionary, &result)
        if status == errSecSuccess, let bytes = result as? Data, bytes.count == 32 {
            return SymmetricKey(data: bytes)
        }
        guard status == errSecItemNotFound, create else { throw CocoaError(.fileReadNoPermission) }
        let key = SymmetricKey(size: .bits256)
        var item = query
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
        let written = SecItemAdd(item as CFDictionary, nil)
        if written == errSecDuplicateItem { return try keychainKey(create: false) }
        guard written == errSecSuccess else { throw CocoaError(.fileWriteNoPermission) }
        return key
    }
}
