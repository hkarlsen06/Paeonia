import Foundation
import Security

/// Account keys have no shared entitlement with a widget, Siri or a notification.
nonisolated struct EncryptionKeychain: EncryptionStorage, PrivateInvitationRemoving {
    private static let group = "48ZSLD4RMP.no.paeonia.app"
    private let service: String
    private let installation: UUID
    private let deployment: URL

    var typedInvitationAttempts: any EncryptionStorage {
        EncryptionKeychain(invitationInbox: deployment, installation: installation)
    }

    init(user: UUID, deployment: URL, installation: UUID) {
        self.deployment = deployment
        let environment = deployment.absoluteString.transcriptHash
        service = "no.paeonia.e2ee.v1." + environment + "." + user.encryptionID
        self.installation = installation
    }

    /// A tapped invitation may arrive before sign-in. Keep that inbox
    /// separate from the vault of every user, including the next to log in.
    init(invitationInbox deployment: URL, installation: UUID) {
        self.deployment = deployment
        service = "no.paeonia.invitation.v1." + deployment.absoluteString.transcriptHash
        self.installation = installation
    }

    /// A removed and reinstalled app is a different endpoint, even if iOS
    /// retained device-only Keychain items. This identifier is not a secret.
    static func installationID(at root: URL = .applicationSupportDirectory) throws -> UUID {
        let manager = FileManager.default
        var directory = root.appending(path: "EncryptionIdentity", directoryHint: .isDirectory)
        try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        var attributes = URLResourceValues()
        attributes.isExcludedFromBackup = true
        try directory.setResourceValues(attributes)
        let file = directory.appending(path: "installation")
        if !manager.fileExists(atPath: file.path) {
            do {
                try Data(UUID().encryptionID.utf8).write(
                    to: file, options: [.withoutOverwriting, .completeFileProtectionUntilFirstUserAuthentication]
                )
            } catch CocoaError.fileWriteFileExists {
                // A simultaneous startup already installed the identifier.
            }
        }
        guard let id = try UUID(uuidString: String(contentsOf: file, encoding: .utf8)) else {
            throw ContentProtectionError.malformed
        }
        return id
    }

    private func query(synchronized: Bool) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrAccessGroup as String: Self.group,
            kSecAttrService as String: synchronized ? service : service + "." + installation.encryptionID,
            kSecAttrSynchronizable as String: synchronized
        ]
    }

    /// Only an interaction restriction is a reason to wait for unlock on
    /// a private invite. Keep the vault's existing enrollment retry policy.
    static func failure(_ status: OSStatus, for name: String) -> any Error {
        guard EncryptionInvitationStore.isCredential(name), status != errSecInteractionNotAllowed else {
            return ContentProtectionError.locked
        }
        if status == errSecSuccess { return ContentProtectionError.malformed }
        return NSError(domain: NSOSStatusErrorDomain, code: Int(status))
    }

    func read(_ name: String, synchronized: Bool) throws -> Data? {
        var query = query(synchronized: synchronized)
        query[kSecAttrAccount as String] = name
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let bytes = result as? Data else { throw Self.failure(status, for: name) }
        return bytes
    }

    func insert(_ value: Data, name: String, synchronized: Bool) throws {
        var query = query(synchronized: synchronized)
        query[kSecAttrAccount as String] = name
        query[kSecValueData as String] = value
        if EncryptionInvitationStore.isCredential(name) {
            guard !synchronized else { throw ContentProtectionError.wrongContext }
            query[kSecAttrAccessible as String] = EncryptionInvitationStore.isBearer(name)
                ? kSecAttrAccessibleWhenUnlockedThisDeviceOnly : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        } else {
            query[kSecAttrAccessible as String] = synchronized
                ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        }
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard try read(name, synchronized: synchronized) == value else {
                throw ContentProtectionError.conflictingRevision
            }
        } else if status != errSecSuccess {
            throw Self.failure(status, for: name)
        }
    }

    func removePrivateInvitationItem(named name: String) throws {
        guard EncryptionInvitationStore.isCredential(name) else { throw ContentProtectionError.wrongContext }
        var query = query(synchronized: false)
        query[kSecAttrAccount as String] = name
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Self.failure(status, for: name) }
    }

    func names(synchronized: Bool) throws -> [String] {
        var query = query(synchronized: synchronized)
        query[kSecMatchLimit as String] = kSecMatchLimitAll
        query[kSecReturnAttributes as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return [] }
        guard status == errSecSuccess, let rows = result as? [[String: Any]] else {
            throw ContentProtectionError.locked
        }
        return try rows.map { row in
            guard let name = row[kSecAttrAccount as String] as? String else { throw ContentProtectionError.malformed }
            return name
        }
    }
}
