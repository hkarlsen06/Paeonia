import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct EncryptionTrustTests {
    @Test func cloudSecretUnlocksOnlyItsAuthenticatedAccountBackup() throws {
        let user = UUID()
        let personal = try PersonalArchive.fresh(userID: user)
        let secret = SymmetricKey(size: .bits256)
        let record = try personal.backup(using: secret)
        let restored = try PersonalArchive.recover(record, userID: user, secret: secret)
        #expect(restored.account == personal.account)
        #expect(restored.key == personal.key)
        #expect(throws: (any Error).self) {
            try PersonalArchive.recover(record, userID: UUID(), secret: secret)
        }
        #expect(throws: (any Error).self) {
            try PersonalArchive.recover(record, userID: user, secret: SymmetricKey(size: .bits256))
        }
        var corrupt = record
        corrupt.backup = Data(repeating: 0, count: 60)
        #expect(throws: (any Error).self) {
            try PersonalArchive.recover(corrupt, userID: user, secret: secret)
        }
    }

    @Test func authenticatedGrantRejectsAChangedRecipientIssuerOrContext() throws {
        let old = InstallationKeys()
        let new = InstallationKeys()
        let stranger = InstallationKeys()
        let material = SymmetricKey(size: .bits256).encryptionBytes
        let aad = Data("trusted device and request".utf8)
        let sealed = try KeyTransfer.seal(material, to: new.agreement.publicKey, from: old.agreement, context: aad)
        #expect(try KeyTransfer.open(
            sealed, using: new.agreement, from: old.agreement.publicKey, context: aad) == material
        )
        #expect(throws: (any Error).self) {
            try KeyTransfer.open(sealed, using: stranger.agreement, from: old.agreement.publicKey, context: aad)
        }
        #expect(throws: (any Error).self) {
            try KeyTransfer.open(sealed, using: new.agreement, from: stranger.agreement.publicKey, context: aad)
        }
        #expect(throws: (any Error).self) {
            try KeyTransfer.open(
                sealed, using: new.agreement, from: old.agreement.publicKey, context: Data("other".utf8)
            )
        }
    }
}
