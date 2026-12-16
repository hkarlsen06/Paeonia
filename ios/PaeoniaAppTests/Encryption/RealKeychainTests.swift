import CryptoKit
import Foundation
import Security
import Testing
@testable import PaeoniaApp

/// Runs in the signed app host. A synthetic synchronizable item exercises the
/// local Security API. Only a second device can prove iCloud delivery.
struct RealKeychainTests {
    @Test func onlyTheAttemptMarkerFollowsTheInstallationAcrossAccountChanges() throws {
        try withInstallation { _, installation in
            let first = try Scope(installation: installation)
            var second = first
            second.user = UUID()
            let marker = "typed-attempt1.bind." + UUID().encryptionID.transcriptHash
            let bearer = TypedInvitationStore.key(for: UUID())
            let data = Data(UUID().encryptionID.utf8)
            let ledger = first.store.typedInvitationAttempts
            let inbox = EncryptionKeychain(invitationInbox: first.deployment, installation: installation)
            defer {
                try? inbox.removePrivateInvitationItem(named: marker)
                try? first.store.removePrivateInvitationItem(named: bearer)
            }
            try first.store.insert(data, name: bearer, synchronized: false)
            try ledger.insert(data, name: marker, synchronized: false)
            #expect(try second.store.read(bearer, synchronized: false) == nil)
            #expect(try inbox.read(bearer, synchronized: false) == nil)
            try EncryptionInvitationStore(first.store).sweep(all: true)
            try EncryptionInvitationStore(inbox).sweep(all: true)
            #expect(try first.store.read(bearer, synchronized: false) == nil)
            #expect(try inbox.read(marker, synchronized: false) == data)
            #expect(try second.store.typedInvitationAttempts.read(marker, synchronized: false) == data)
            #expect(try ledger.read(marker, synchronized: true) == nil)
            second.installation = UUID()
            #expect(try second.store.typedInvitationAttempts.read(marker, synchronized: false) == nil)
        }
    }

    @Test func aPrivateInvitationCanOnlyBeUsedOnItsUnlockedInstallation() throws {
        try withInstallation { _, installation in
            let scope = try Scope(installation: installation)
            let name = "private-invite1." + UUID().encryptionID
            let local = Item(scope: scope, name: name, synchronized: false)
            try local.withInserted(access: kSecAttrAccessibleWhenUnlockedThisDeviceOnly) { () throws in
                var fresh = scope
                fresh.installation = UUID()
                #expect(try fresh.store.read(name, synchronized: false) == nil)
                #expect(try scope.store.read(name, synchronized: true) == nil)
                #expect(throws: ContentProtectionError.wrongContext) {
                    try scope.store.insert(local.marker, name: name, synchronized: true)
                }
                #expect(throws: ContentProtectionError.wrongContext) {
                    try scope.store.removePrivateInvitationItem(named: "secret." + UUID().encryptionID)
                }
            }
        }
    }

    @Test func privateAndSynchronizedItemsHaveDifferentInstallationScopes() throws {
        try withInstallation { root, originalID in
            let scope = try Scope(installation: originalID)
            let name = "secret." + UUID().uuidString.lowercased()
            let local = Item(scope: scope, name: name, synchronized: false)
            let recovery = Item(scope: scope, name: name, synchronized: true)
            try local.withInserted {
                #expect(try scope.store.read(name, synchronized: true) == nil)
                #expect(try scope.store.names(synchronized: true).isEmpty)
                try recovery.withInserted {
                    #expect(try scope.store.read(name, synchronized: false) == local.marker)
                    #expect(try scope.store.read(name, synchronized: true) == recovery.marker)
                    #expect(try scope.store.names(synchronized: false) == [name])
                    #expect(try scope.store.names(synchronized: true) == [name])
                    var next = scope
                    next.installation = try EncryptionKeychain.installationID(at: root.appending(path: "reinstall"))
                    try #require(next.installation != originalID)
                    #expect(try next.store.read(name, synchronized: false) == nil)
                    #expect(try next.store.names(synchronized: false).isEmpty)
                    #expect(try next.store.read(name, synchronized: true) == recovery.marker)
                    let fresh = Item(scope: next, name: name, synchronized: false)
                    try fresh.withInserted { () throws in
                        #expect(try next.store.read(name, synchronized: false) == fresh.marker)
                        #expect(try scope.store.read(name, synchronized: false) == local.marker)
                        #expect(try next.store.read(name, synchronized: true) == recovery.marker)
                    }
                    #expect(try next.store.read(name, synchronized: false) == nil)
                }
                #expect(try scope.store.read(name, synchronized: true) == nil)
            }
            #expect(try scope.store.read(name, synchronized: false) == nil)
        }
    }

    @Test func signedItemsStayInTheApplicationKeychain() throws {
        let scope = try Scope(installation: UUID())
        var otherUser = scope
        otherUser.user = UUID()
        var otherDeployment = scope
        otherDeployment.deployment = try Scope.localDeployment()
        for sync in [false, true] {
            let name = (sync ? "secret." : "device.") + UUID().uuidString.lowercased()
            let item = Item(scope: scope, name: name, synchronized: sync)
            try item.withInserted {
                for other in [otherUser, otherDeployment] {
                    #expect(try other.store.read(name, synchronized: sync) == nil)
                    #expect(try other.store.names(synchronized: sync).isEmpty)
                }
                // A retried write is safe. A conflicting value must never replace the first.
                try scope.store.insert(item.marker, name: name, synchronized: sync)
                #expect(throws: ContentProtectionError.conflictingRevision) {
                    try scope.store.insert(item.conflict, name: name, synchronized: sync)
                }
                #expect(try scope.store.read(name, synchronized: sync) == item.marker)
                #expect(try scope.store.read(name, synchronized: !sync) == nil)
                try item.checkAttributes()
            }
            #expect(try scope.store.names(synchronized: sync).isEmpty)
            #expect(throws: CancellationError.self) {
                try item.withInserted { throw CancellationError() }
            }
            #expect(try scope.store.read(name, synchronized: sync) == nil)
        }
    }

    @Test func installationMarkerIsPrivateStableAndFailsClosed() throws {
        try withInstallation { root, originalID in
            let directory = root.appending(path: "EncryptionIdentity")
            let marker = directory.appending(path: "installation")
            let flags = try directory.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(flags.isExcludedFromBackup == true)
            #expect(try EncryptionKeychain.installationID(at: root) == originalID)
            #expect(try String(contentsOf: marker, encoding: .utf8) == originalID.uuidString.lowercased())
            let damaged = Data("synthetic-invalid-installation".utf8)
            try damaged.write(to: marker)
            #expect(throws: ContentProtectionError.malformed) { try EncryptionKeychain.installationID(at: root) }
            #expect(try Data(contentsOf: marker) == damaged)
        }
    }
}

private extension RealKeychainTests {
    func withInstallation(_ body: (URL, UUID) throws -> Void) throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "paeonia-keychain-test-" + UUID().uuidString)
        // No cleanup is registered if the directory already exists.
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer {
            do { try files.removeItem(at: root) } catch { Issue.record("Synthetic installation cleanup failed.") }
        }
        try body(root, EncryptionKeychain.installationID(at: root))
    }

    struct Scope {
        var user = UUID()
        var deployment: URL
        var installation: UUID

        init(installation: UUID) throws {
            self.installation = installation
            deployment = try Self.localDeployment()
        }

        static func localDeployment() throws -> URL {
            try #require(URL(string: "http://127.0.0.1:3210/synthetic/" + UUID().uuidString))
        }

        var store: EncryptionKeychain {
            EncryptionKeychain(user: user, deployment: deployment, installation: installation)
        }

        // Independently derive the expected namespace instead of calling production's query builder.
        func service(synchronized: Bool) -> String {
            let hash = SHA256.hash(data: Data(deployment.absoluteString.utf8))
            let environment = hash.map { String(format: "%02x", $0) }.joined()
            let service = "no.paeonia.e2ee.v1." + environment + "." + user.uuidString.lowercased()
            return synchronized ? service : service + "." + installation.uuidString.lowercased()
        }
    }

    struct Item {
        private static let application = "48ZSLD4RMP.no.paeonia.app"
        private static let shared = ["48ZSLD4RMP.no.paeonia.shared", "group.no.paeonia.app"]
        let scope: Scope
        let name: String
        let synchronized: Bool
        let marker = Data("synthetic-test-marker-\(UUID().uuidString)".utf8)
        let conflict = Data("synthetic-conflict-\(UUID().uuidString)".utf8)

        private func query(group: String) -> [String: Any] {
            [
                kSecClass as String: kSecClassGenericPassword,
                kSecAttrService as String: scope.service(synchronized: synchronized),
                kSecAttrAccount as String: name,
                kSecAttrAccessGroup as String: group,
                kSecAttrSynchronizable as String: synchronized,
            ]
        }

        func withInserted(access: CFString? = nil, _ body: () throws -> Void) throws {
            // Examine attributes only before reserving the tuple. No pre-existing item
            // is read as data, overwritten, or eligible for the deferred cleanup.
            let groups = [Self.application] + Self.shared
            for group in groups {
                try #require(try attributes(in: group) == nil, "Synthetic tuple already occupied. Refusing to write.")
            }
            defer { for group in groups { removeOwnMarker(from: group) } }
            do {
                try #require(try scope.store.read(name, synchronized: synchronized) == nil)
                try scope.store.insert(marker, name: name, synchronized: synchronized)
                try #require(try scope.store.read(name, synchronized: synchronized) == marker)
                try checkAttributes(access: access)
                try body()
            } catch ContentProtectionError.locked {
                Issue.record("""
                The signed test host could not access the real Paeonia Keychain. Check the simulator or device is
                unlocked, supports synchronizable items and has the app and shared Keychain entitlements.
                """)
                throw ContentProtectionError.locked
            }
        }

        private func attributes(in group: String) throws -> [String: Any]? {
            var request = query(group: group)
            request[kSecMatchLimit as String] = kSecMatchLimitOne
            request[kSecReturnAttributes as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(request as CFDictionary, &result)
            if status == errSecItemNotFound { return nil }
            try #require(status == errSecSuccess, """
            Security.framework could not inspect the synthetic Keychain item (OSStatus \(status)).
            Check signed app-host entitlements, simulator access groups and synchronizable item support.
            """)
            return try #require(result as? [String: Any], "The host returned no Keychain attributes.")
        }

        func checkAttributes(access: CFString? = nil) throws {
            let row = try #require(try attributes(in: Self.application))
            let expected = synchronized
                ? kSecAttrAccessibleAfterFirstUnlock : kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            #expect(row[kSecAttrAccessible as String] as? String == (access ?? expected) as String)
            #expect(row[kSecAttrAccessGroup as String] as? String == Self.application)
            #expect(row[kSecAttrService as String] as? String == scope.service(synchronized: synchronized))
            #expect(row[kSecAttrAccount as String] as? String == name)
            #expect((row[kSecAttrSynchronizable as String] as? Bool ?? false) == synchronized)
            for group in Self.shared {
                #expect(try attributes(in: group) == nil)
            }
        }

        private func removeOwnMarker(from group: String) {
            let exact = query(group: group)
            var read = exact
            read[kSecMatchLimit as String] = kSecMatchLimitOne
            read[kSecReturnData as String] = true
            var result: CFTypeRef?
            let status = SecItemCopyMatching(read as CFDictionary, &result)
            if status == errSecItemNotFound { return }
            guard status == errSecSuccess, let bytes = result as? Data,
                  bytes == marker || bytes == conflict else {
                Issue.record("Refusing to delete an unverified test item (OSStatus \(status)).")
                return
            }
            let deleted = SecItemDelete(exact as CFDictionary)
            #expect(deleted == errSecSuccess, "Synthetic Keychain cleanup failed (OSStatus \(deleted)).")
        }
    }
}
