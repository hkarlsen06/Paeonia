import CryptoKit
import Foundation

/// Signing out keeps this installation's keys on the device, so the same
/// person can sign in there again without a new approval. Its own signature
/// takes it off the device list on the person's other devices, and puts it
/// back when it signs in again. Its certificate stays valid for what it
/// already signed, including the current relationship key.
package nonisolated struct InstallationPresence: Encodable, Sendable {
    package enum Change: String, Sendable {
        case signedOut = "signout1"
        case signedIn = "resume1"
    }

    package let change: Change
    @EncryptionID package var deviceID: UUID
    @EncryptionID package var archiveID: UUID
    package let proof: Data

    enum CodingKeys: String, CodingKey {
        case proof
        case deviceID = "device_id"
        case archiveID = "archive_id"
    }

    package init(_ change: Change, user: UUID, archive: UUID, device: UUID, key: P256.Signing.PrivateKey) throws {
        self.change = change
        _deviceID = EncryptionID(wrappedValue: device)
        _archiveID = EncryptionID(wrappedValue: archive)
        proof = try [change.rawValue, user.encryptionID, archive.encryptionID, device.encryptionID]
            .joined(separator: ".").signed(by: key)
    }
}

nonisolated extension EncryptionPerson {
    /// Installations hidden from this person's list. The current one always shows.
    func listed(_ device: EncryptionDevice, current: UUID) -> Bool {
        device.id == current || signedOut?.contains(device.id) != true
    }
}
