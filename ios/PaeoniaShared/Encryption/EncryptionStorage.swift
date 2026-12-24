import CryptoKit
import Foundation

/// Storage is partitioned by account and deployment. Items are immutable. Distinct
/// generations must coexist while installing an update or restoring a backup.
package nonisolated protocol EncryptionStorage: Sendable {
    /// One non-secret attempt marker must span sign-ins on the same installation.
    var typedInvitationAttempts: any EncryptionStorage { get }
    func read(_ name: String, synchronized: Bool) throws -> Data?
    func insert(_ value: Data, name: String, synchronized: Bool) throws
    func names(synchronized: Bool) throws -> [String]
}

nonisolated extension EncryptionStorage {
    // Single-owner clients keep all local markers in their existing store.
    package var typedInvitationAttempts: any EncryptionStorage { self }
}

package nonisolated struct EncryptionVault: Sendable {
    package let user: UUID
    package let storage: any EncryptionStorage

    package init(user: UUID, storage: any EncryptionStorage) {
        self.user = user
        self.storage = storage
    }

    /// The device-only item is committed before the first network attempt.
    /// It holds the recovery secret for generation one on the creating phone.
    /// Its bytes never form part of the request or a synchronized item.
    private struct Setup: Codable {
        let creation: VaultCreation
        let secret: Data
    }

    private func setup() throws -> Setup? {
        guard let bytes = try item("setup") else { return nil }
        let record = try JSONDecoder().decode(Setup.self, from: bytes)
        let account = record.creation.account
        guard record.secret.count == 32, account.userID == user, account.generation == 1,
              let keys = try installation(for: account.archiveID),
              try keys.proposal(userID: user, archiveID: account.archiveID).transcript ==
                record.creation.device.transcript
        else { throw ContentProtectionError.wrongContext }
        return record
    }

    func prepareCreation() throws -> VaultCreation {
        if let record = try setup() { return record.creation }
        let archive = try PersonalArchive.fresh(userID: user)
        let keys = InstallationKeys()
        let secret = SymmetricKey(size: .bits256)
        let creation = try VaultCreation(archive: archive, installation: keys, secret: secret)
        try install(keys, for: archive.account.archiveID)
        let record = Setup(creation: creation, secret: secret.encryptionBytes)
        try put(JSONEncoder().encode(record), at: "setup")
        return creation
    }

    func createdHere(_ account: EncryptionAccount) throws -> Bool {
        guard account.generation == 1, let record = try setup() else { return false }
        return record.creation.account.transcript == account.transcript &&
            record.creation.account.signature == account.signature
    }

    package func item(_ key: String, sync: Bool = false) throws -> Data? {
        try storage.read(key, synchronized: sync)
    }

    func put(_ data: Data, at name: String, sync: Bool = false) throws {
        if let existing = try item(name, sync: sync) {
            guard existing == data else { throw ContentProtectionError.conflictingRevision }
            return
        }
        try storage.insert(data, name: name, synchronized: sync)
        guard try item(name, sync: sync) == data else { throw ContentProtectionError.missingKey }
    }

    package func installation(for archive: UUID) throws -> InstallationKeys? {
        try item("device." + archive.encryptionID).map { try JSONDecoder().decode(InstallationKeys.self, from: $0) }
    }

    /// A local presentation preference. A new installation gets its own
    /// choice, and a later explicit save is always allowed.
    package func deferCloudRecovery(for device: UUID) throws {
        try put(Data([1]), at: "later." + device.encryptionID)
    }

    func deferredCloudRecovery(for device: UUID) -> Bool {
        (try? item("later." + device.encryptionID)) != nil
    }

    /// How this phone checked the pair is only a label. Two phones may have
    /// used different methods to confirm exactly the same signed agreement.
    /// Their immutable, synchronized pins must still agree byte for byte.
    func rememberCheck(_ method: EncryptionAccessState.AutomaticCheck?, for pin: EncryptionPin) throws {
        guard let method, let hash = pin.epochHash else { return }
        try put(Data(method.rawValue.utf8), at: "checked." + hash)
    }

    func checkLabel(for pin: EncryptionPin) -> EncryptionAccessState.AutomaticCheck? {
        guard let hash = pin.epochHash, let data = try? item("checked." + hash),
              let label = String(data: data, encoding: .utf8) else { return nil }
        return .init(rawValue: label)
    }

    package func install(_ keys: InstallationKeys, for archive: UUID) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        try put(encoder.encode(keys), at: "device." + archive.encryptionID)
    }

    package func secret(for archive: UUID, synchronized: Bool) throws -> SymmetricKey? {
        if !synchronized, let record = try setup(), record.creation.account.archiveID == archive {
            return SymmetricKey(data: record.secret)
        }
        guard let bytes = try item("secret." + archive.encryptionID, sync: synchronized) else { return nil }
        guard bytes.count == 32 else { throw ContentProtectionError.malformed }
        return SymmetricKey(data: bytes)
    }

    package func save(_ secret: SymmetricKey, for archive: UUID, synchronized: Bool) throws {
        guard secret.bitCount == 256 else { throw ContentProtectionError.malformed }
        try put(secret.encryptionBytes, at: "secret." + archive.encryptionID, sync: synchronized)
    }

    /// Local and iCloud pins are append-only so a late write from a stale
    /// device cannot overwrite a newer pin or a separation tombstone.
    package func pins() throws -> [EncryptionPin] {
        var result: [EncryptionPin] = []
        for sync in [false, true] {
            for name in try storage.names(synchronized: sync) where name.hasPrefix("pin.") {
                guard let data = try item(name, sync: sync) else { throw ContentProtectionError.missingKey }
                let pin = try JSONDecoder().decode(EncryptionPin.self, from: data)
                guard pin.user == user, pin.itemName == name else { throw ContentProtectionError.wrongContext }
                if !result.contains(pin) { result.append(pin) }
            }
        }
        return result
    }

    func containsRecoveryItem() throws -> Bool {
        try [false, true].contains { sync in
            try storage.names(synchronized: sync).contains { $0.hasPrefix("secret.") }
        }
    }

    package func record(_ pin: EncryptionPin, synchronize: Bool) throws {
        guard pin.user == user else { throw ContentProtectionError.wrongContext }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let bytes = try encoder.encode(pin)
        try put(bytes, at: pin.itemName)
        if synchronize { try put(bytes, at: pin.itemName, sync: true) }
    }
}

nonisolated extension EncryptionPin {
    var itemName: String {
        ["pin", String(generation), couple?.encryptionID ?? "-", String(epochNumber), ended ? "end" : "open"]
            .joined(separator: ".")
    }

    package func retired() -> EncryptionPin {
        var value = self
        value.ended = true
        return value
    }

    static func highWater(_ pins: [Self], owner: EncryptionAccount) throws -> [Self] {
        for pin in pins {
            guard pin.user == owner.userID, pin.generation <= owner.generation else {
                throw ContentProtectionError.revoked
            }
            if pin.generation == owner.generation { try pin.checkOwner(owner) }
        }
        return pins.filter { $0.generation == owner.generation }
    }

    /// Each signed epoch commits to its predecessor. A new installation needs
    /// the latest pin for each couple, including any separation at that head.
    /// Sending every past check can exceed the approval packet size.
    static func transferHeads(_ pins: [Self], owner: EncryptionAccount) throws -> [Self] {
        let current = try highWater(pins, owner: owner)
        let couples = Set(current.compactMap(\.couple))
        return try [Self(owner: owner)] + couples.sorted().compactMap { try highest(current, for: $0) }
    }

    static func highest(_ pins: [Self], for couple: UUID) throws -> Self? {
        let candidates = pins.filter { $0.couple == couple }
        guard let high = candidates.map(\.epochNumber).max() else { return nil }
        let last = candidates.filter { $0.epochNumber == high }
        guard let head = last.first,
              last.allSatisfy({ $0.epochHash == head.epochHash && $0.partnerHash == head.partnerHash })
        else { throw ContentProtectionError.revoked }
        return last.first(where: \.ended) ?? head
    }
}
