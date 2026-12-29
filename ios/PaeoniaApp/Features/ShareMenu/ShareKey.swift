import CryptoKit
import Foundation

/// The only key that opens what the share menu seals, for one person in one couple. It stays in the app's own
/// keychain group and has nothing to do with the couple's keys. When the person signs out or the couple ends it
/// goes, and then nothing that still waits can ever be opened.
nonisolated struct ShareKey: Codable, Equatable, Sendable {
    let door: UUID
    let userID: UUID
    let coupleID: UUID
    private let key: Data

    init(userID: UUID, coupleID: UUID) {
        door = UUID()
        self.userID = userID
        self.coupleID = coupleID
        key = P256.KeyAgreement.PrivateKey().rawRepresentation
    }

    var privateKey: P256.KeyAgreement.PrivateKey {
        get throws { try P256.KeyAgreement.PrivateKey(rawRepresentation: key) }
    }

    func belongs(to account: CameraSender.Account) -> Bool {
        userID == account.userID && coupleID == account.coupleID
    }

    /// Readable from the first unlock after a restart, so the app can send with the phone locked.
    static let item = ShareKeychainItem(
        service: "no.paeonia.share.key.v1", group: "48ZSLD4RMP.no.paeonia.app",
        accessible: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly as String)
}
