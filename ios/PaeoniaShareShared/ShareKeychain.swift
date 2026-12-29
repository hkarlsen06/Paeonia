import Foundation
import Security

/// One device-only keychain item.
nonisolated struct ShareKeychainItem: Sendable {
    struct Failure: Error { let status: OSStatus }

    let service: String
    let group: String
    let accessible: String

    /// What the share menu may read: the key it seals with and the questions it lists. The extension reaches this
    /// group alone, never the group with the couple's keys or the one with the sign-in. Closed while the phone is
    /// locked.
    static let door = ShareKeychainItem(
        service: "no.paeonia.share.door.v1", group: "48ZSLD4RMP.no.paeonia.app.share",
        accessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String)

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "current",
            kSecAttrAccessGroup as String: group,
            kSecAttrSynchronizable as String: false,
        ]
    }

    /// Nil when there is none. It throws when iOS keeps it closed.
    func read() throws -> Data? {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = result as? Data else { throw Failure(status: status) }
        return data
    }

    func write(_ data: Data) throws {
        let new = [kSecValueData as String: data, kSecAttrAccessible as String: accessible] as [String: Any]
        var status = SecItemUpdate(query as CFDictionary, new as CFDictionary)
        if status == errSecItemNotFound {
            status = SecItemAdd(query.merging(new) { $1 } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw Failure(status: status) }
    }

    func remove() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure(status: status) }
    }
}
