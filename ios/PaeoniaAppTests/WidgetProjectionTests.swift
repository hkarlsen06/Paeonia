import CryptoKit
import Foundation
import Security
import Testing
@testable import PaeoniaApp

struct WidgetProjectionTests {
    @Test func privateFilesAreBoundToTheirContainerPathAndCurrentKey() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = root.appending(path: "Widget/previews")
        let preview = directory.appending(path: "small-1.png")
        let other = directory.appending(path: "large-1.png")
        let metadata = root.appending(path: "Widget/current.json")
        let keys = WidgetProjectionKeychain.previews(in: root)
        defer {
            try? keys.remove()
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        #expect(keys.account == WidgetProjectionKeychain.previews(in: root).account)
        let marker = Data("PRIVATE-WIDGET-MARKER-37e4".utf8)
        try WidgetProjection.write(marker, to: preview, in: root)
        let sealed = try Data(contentsOf: preview)
        #expect(!sealed.contains(marker))
        #expect(try WidgetProjection.read(preview, in: root) == marker)
        try sealed.write(to: other)
        #expect(throws: (any Error).self) { try WidgetProjection.read(other, in: root) }
        try marker.write(to: metadata)
        #expect(throws: (any Error).self) { try WidgetProjection.read(metadata, in: root) }
        try sealed.dropLast().write(to: preview)
        #expect(throws: (any Error).self) { try WidgetProjection.read(preview, in: root) }
        try sealed.write(to: preview)
        try keys.remove()
        #expect(throws: (any Error).self) { try WidgetProjection.read(preview, in: root) }
        try WidgetProjection.write(marker, to: metadata, in: root)
        #expect(throws: (any Error).self) { try WidgetProjection.read(preview, in: root) }
        #expect(try WidgetProjection.read(metadata, in: root) == marker)
        #expect(throws: (any Error).self) { try WidgetProjection.read(preview, in: directory) }
    }

    /// 1.0.2 saved the widgets' key so that it opens only while the phone is unlocked.
    @Test func theWidgetsKeyMovesWithoutChangingAndNeverComesBack() throws {
        let keys = WidgetProjectionKeychain(
            service: "no.paeonia.widget.projections.v1", account: UUID().uuidString,
            group: PaeoniaClerk.keychainAccessGroup
        )
        defer { try? keys.remove() }
        let item: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: keys.service,
            kSecAttrAccount as String: keys.account, kSecAttrAccessGroup as String: keys.group,
        ]
        func saved() throws -> (key: Data, access: String) {
            var found: CFTypeRef?
            let query = item.merging([
                kSecReturnData as String: true, kSecReturnAttributes as String: true,
            ]) { $1 }
            try #require(SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess)
            let row = try #require(found as? [String: Any])
            return try (
                #require(row[kSecValueData as String] as? Data),
                #require(row[kSecAttrAccessible as String] as? String)
            )
        }
        let key = Data(repeating: 7, count: 32)
        let old = item.merging([
            kSecValueData as String: key,
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
        ]) { $1 }
        try #require(SecItemAdd(old as CFDictionary, nil) == errSecSuccess)

        for _ in 0..<2 {
            try keys.updateAccess(appLock: false)
            #expect(try saved() == (key, kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String))
        }
        // App lock is switched on.
        try keys.updateAccess(appLock: true)
        #expect(try saved() == (key, kSecAttrAccessibleWhenUnlockedThisDeviceOnly as String))
        // Someone signs out.
        try keys.remove()
        try keys.updateAccess(appLock: false)
        #expect(throws: (any Error).self) { try keys.read() }
    }

    /// A simulator keeps no protection class.
    #if os(iOS) && !targetEnvironment(simulator)
    @Test func onlyTheWidgetsFilesOpenOnALockedPhone() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? WidgetProjectionKeychain.previews(in: root).remove()
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(
            at: root.appending(path: "Widget/previews"), withIntermediateDirectories: true
        )
        let widget = ["Widget/dates", "Widget/approval", "Widget/previews/small-1.png"]
        for path in widget + ["Widget/partner-weather"] {
            try WidgetProjection.write(Data(path.utf8), to: root.appending(path: path), in: root)
        }
        WidgetProjection.updateProtection(in: root, appLock: { false })
        for path in widget + ["Widget/partner-weather"] {
            let file = root.appending(path: path)
            #expect(try WidgetProjection.read(file, in: root) == Data(path.utf8))
            let saved = try FileManager.default.attributesOfItem(atPath: file.path)[.protectionKey]
            #expect(
                saved as? FileProtectionType
                    == (widget.contains(path) ? .completeUntilFirstUserAuthentication : .complete)
            )
        }
    }
    #endif

    @Test func theSameKeyIsRemovedAfterDeletingThePreviewDirectory() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        let preview = root.appending(path: "Local/Avatars")
        let initial = WidgetProjectionKeychain.previews(in: preview)
        defer { try? files.removeItem(at: root) }
        try files.createDirectory(at: preview, withIntermediateDirectories: true)
        let written = WidgetProjectionKeychain.previews(in: preview)
        defer { try? written.remove() }
        _ = try written.forWriting()
        try files.removeItem(at: root)
        let after = WidgetProjectionKeychain.previews(in: preview)
        #expect(initial.account == written.account)
        #expect(after.account == written.account)
        try after.remove()
        #expect(throws: (any Error).self) { try written.read() }
    }

    @Test func symbolicLinksCannotSubstituteAValidButDifferentPreview() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let directory = root.appending(path: "Widget/previews")
        let original = directory.appending(path: "small-1.png")
        let other = directory.appending(path: "small-2.png")
        defer {
            try? WidgetProjectionKeychain.previews(in: root).remove()
            try? FileManager.default.removeItem(at: root)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try WidgetProjection.write(Data([1]), to: original, in: root)
        try FileManager.default.createSymbolicLink(at: other, withDestinationURL: original)
        #expect(throws: (any Error).self) { try WidgetProjection.read(other, in: root) }
        #expect(throws: (any Error).self) { try WidgetProjection.write(Data([2]), to: other, in: root) }
    }

    @Test func creatingAPreviewRefusesLinkedDirectoriesAndDanglingLinks() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: UUID().uuidString)
        let actual = root.appending(path: "Widget/original")
        let directory = root.appending(path: "Widget/previews")
        let original = actual.appending(path: "small-1.png")
        let preview = directory.appending(path: "small-1.png")
        defer {
            try? WidgetProjectionKeychain.previews(in: root).remove()
            try? files.removeItem(at: root)
        }
        try files.createDirectory(at: actual, withIntermediateDirectories: true)
        try files.createSymbolicLink(at: directory, withDestinationURL: actual)
        #expect(throws: CocoaError.self) { try WidgetProjection.write(Data([1]), to: preview, in: root) }
        #expect(!files.fileExists(atPath: original.path))
        try files.removeItem(at: directory)
        try files.createDirectory(at: directory, withIntermediateDirectories: false)
        try files.createSymbolicLink(at: preview, withDestinationURL: original)
        #expect(throws: CocoaError.self) { try WidgetProjection.write(Data([2]), to: preview, in: root) }
        #expect(try files.destinationOfSymbolicLink(atPath: preview.path) == original.path)
        try files.removeItem(at: preview)
        try WidgetProjection.write(Data([3]), to: preview, in: root)
        #expect(try WidgetProjection.read(preview, in: root) == Data([3]))
    }
}
