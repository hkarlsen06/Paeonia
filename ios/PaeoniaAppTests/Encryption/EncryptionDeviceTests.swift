import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// File protection applies only on a physical phone, so run this suite on one as well.
nonisolated struct EncryptionDeviceTests {
    @Test func sealedAndOpenedMediaFilesAreProtected() throws {
        let files = FileManager.default
        let root = files.temporaryDirectory.appending(path: "paeonia-test-" + UUID().uuidString)
        try files.createDirectory(at: root, withIntermediateDirectories: false)
        defer { try? files.removeItem(at: root) }
        let sealed = root.appending(path: "sealed")
        let clear = root.appending(path: "open")
        let key = SymmetricKey(size: .bits256)
        let context = Data("synthetic-stream".utf8)
        let media = Data(repeating: 7, count: 1_500_000)

        _ = try EncryptedMediaStream.seal(media, to: sealed, key: key, context: context)
        try checkProtection(sealed, plaintext: false)
        _ = try EncryptedMediaStream.openFile(
            sealed, to: clear, key: key, context: context, plaintextLength: media.count
        )
        try checkProtection(clear, plaintext: true)
        #expect(try Data(contentsOf: clear) == media)
    }

    private func checkProtection(_ url: URL, plaintext: Bool) throws {
        #expect(try url.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        #expect((attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600)
        #if os(iOS) && !targetEnvironment(simulator)
        let applied = try url.resourceValues(forKeys: [.fileProtectionKey]).fileProtection
        #expect(applied == (plaintext ? .complete : .completeUntilFirstUserAuthentication))
        #endif
    }
}
