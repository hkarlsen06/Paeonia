import CryptoKit
import Foundation
import Security
import Synchronization

/// Device-only keys, independent of every content, device and recovery key.
/// Only the app and WidgetKit have the projection access group. The retry key
/// stays in the app's private group and never appears in a shared container.
nonisolated struct WidgetProjectionKeychain {
    let service: String
    let account: String
    let group: String

    #if !WIDGET_EXTENSION
    private struct CacheKey: Hashable, Sendable {
        let service: String
        let account: String
        let group: String
    }

    /// Cached App Group canonical path (constant for the life of the process).
    private static let sharedAppGroupCanonicalPath: String? = FileManager.default.containerURL(
        forSecurityApplicationGroupIdentifier: "group.no.paeonia.app"
    ).map(canonicalPath)

    /// App-process key cache. Only the main app provisions or removes projection keys,
    /// and `remove()` clears its entry immediately so privacy purges take effect at once.
    /// WidgetKit runs in a separate process and always reads Keychain directly.
    private static let cachedKeys = Mutex<[CacheKey: SymmetricKey]>([:])
    private static let removalGeneration = Mutex<UInt64>(0)

    static var currentRemovalGeneration: UInt64 {
        removalGeneration.withLock { $0 }
    }

    private var cacheKey: CacheKey {
        CacheKey(service: service, account: account, group: group)
    }
    #endif

    static func previews(in container: URL) -> Self {
        let path = canonicalPath(container)
        #if WIDGET_EXTENSION
        let group = PaeoniaClerk.keychainAccessGroup
        #else
        // Welcome previews and the foreground avatar live in the app's own sandbox.
        let group = path == sharedAppGroupCanonicalPath ? PaeoniaClerk.keychainAccessGroup : "48ZSLD4RMP.no.paeonia.app"
        #endif
        return Self(
            service: "no.paeonia.widget.projections.v1",
            account: Data(SHA256.hash(data: Data(path.utf8))).base64EncodedString(),
            group: group
        )
    }

    /// Cleanup can run after the preview directory has disappeared. Resolve
    /// the existing ancestor so creation and removal use the same Keychain item.
    private static func canonicalPath(_ container: URL) -> String {
        var directory = container
        var missing = [String]()
        while directory.pathComponents.count > 1, !FileManager.default.fileExists(atPath: directory.path) {
            missing.append(directory.lastPathComponent)
            directory.deleteLastPathComponent()
        }
        let resolved = directory.standardizedFileURL.resolvingSymlinksInPath()
        return missing.reversed().reduce(resolved) { $0.appending(path: $1) }.path
    }

    #if !WIDGET_EXTENSION
    static func pendingUpload(id: UUID, scope: String) -> Self {
        Self(
            service: "no.paeonia.widget.pending.v1", account: "\(scope).\(id.uuidString)",
            group: "48ZSLD4RMP.no.paeonia.app"
        )
    }
    #endif

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecAttrAccessGroup as String: group,
            kSecAttrSynchronizable as String: false,
        ]
    }

    func read() throws -> SymmetricKey {
        #if !WIDGET_EXTENSION
        if let cached = Self.cachedKeys.withLock({ $0[cacheKey] }) {
            return cached
        }
        #endif
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data, data.count == 32 else {
            throw KeychainError(status: status)
        }
        let key = SymmetricKey(data: data)
        #if !WIDGET_EXTENSION
        Self.cachedKeys.withLock { $0[cacheKey] = key }
        #endif
        return key
    }

    /// Only the app provisions projection keys. A widget waking after a purge
    /// cannot establish access again, even if a refresh is still running.
    func forWriting() throws -> SymmetricKey {
        #if WIDGET_EXTENSION
        return try read()
        #else
        do {
            return try read()
        } catch let error as KeychainError where error.status == errSecItemNotFound {
            let key = SymmetricKey(size: .bits256)
            var item = query
            item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            item[kSecValueData as String] = key.withUnsafeBytes { Data($0) }
            let status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem { return try read() }
            guard status == errSecSuccess else { throw KeychainError(status: status) }
            Self.cachedKeys.withLock { $0[cacheKey] = key }
            return key
        }
        #endif
    }

    func remove() throws {
        #if !WIDGET_EXTENSION
        _ = Self.cachedKeys.withLock { $0.removeValue(forKey: cacheKey) }
        Self.removalGeneration.withLock { $0 &+= 1 }
        #endif
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw KeychainError(status: status)
        }
    }

    private struct KeychainError: Error {
        let status: OSStatus
    }
}
