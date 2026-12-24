import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct DataExportOwnerTests {
    private struct Closed {
        let copy: DataExportFixture
        let vault: EncryptionVault
        let owner: EncryptionPerson
        let secret: SymmetricKey
        let keys: InstallationKeys
        let job: DataExport
        let bytes: Data

        init() throws {
            let fixture = DataExportFixture()
            let me = fixture.pair.alice.id
            let previous = try PersonalArchive.fresh(userID: me)
            let oldKeys = InstallationKeys()
            var device = try previous.certify(oldKeys)
            let signer = try device.verified(under: previous.account)
            fixture.encryption.install(try EncryptionSession(
                identity: .init(
                    userID: me, deviceID: device.id, coupleID: fixture.pair.couple,
                    partnerID: fixture.pair.bob.id, epochID: fixture.pair.epoch
                ),
                archiveID: previous.account.archiveID, archiveKey: previous.key,
                signingKey: oldKeys.signing, archives: previous.archiveKeys,
                epochs: [fixture.pair.epoch: fixture.pair.shared], signers: [device.id: signer]
            ))
            bytes = try fixture.part([fixture.note()])
            fixture.encryption.lock()
            copy = fixture

            let next = try previous.rotated()
            var prior = previous.account
            prior.supersededAt = "2026-12-13T00:00:00.000Z"
            device.revokedAt = prior.supersededAt
            keys = InstallationKeys()
            secret = SymmetricKey(size: .bits256)
            owner = try EncryptionPerson(
                userID: me, accounts: [prior, next.backup(using: secret)],
                devices: [device, next.certify(keys)]
            )
            vault = EncryptionVault(user: me, storage: LifecycleStore())
            try vault.install(keys, for: next.account.archiveID)
            try vault.save(secret, for: next.account.archiveID, synchronized: false)
            try vault.record(EncryptionPin(owner: prior), synchronize: false)
            try vault.record(EncryptionPin(owner: next.account), synchronize: false)
            var ready = fixture.export(length: bytes.count)
            ready.ownerArchiveID = next.account.archiveID
            job = ready
        }

        func transfer(
            storage: EncryptionVault? = nil, lookup: (@Sendable () -> EncryptionPerson?)? = nil
        ) -> DataExportTransfer {
            let isolated = DataExportOwner(vault: { _ in storage ?? vault }, read: { proof in
                let archive = try #require(job.ownerArchiveID)
                let transcript = [
                    "export-owner1", owner.userID.encryptionID, job.id.encryptionID,
                    archive.encryptionID, keys.id.encryptionID
                ].joined(separator: ".")
                try transcript.verify(signature: proof.signature, key: keys.signing.publicKey)
                let encoded = try JSONEncoder().encode(proof)
                let arguments = try JSONDecoder().decode([String: String].self, from: encoded)
                #expect(arguments == [
                    "p_export_id": job.id.encryptionID, "p_device_id": keys.id.encryptionID,
                    "p_archive_id": archive.encryptionID, "p_signature": proof.signature.base64EncodedString()
                ])
                if let lookup { return lookup() }
                return owner
            })
            return DataExportTransfer(
                export: job, encryption: copy.encryption, downloader: DataExportFixture.TestDownload(bytes: bytes),
                current: { job }, owner: isolated
            )
        }

        func download(_ transfer: DataExportTransfer) async throws -> DataExportReceipt {
            try await transfer.download(links: [copy.link(bytes)], proof: copy.proof) { _ in }
        }
    }

    @Test func approvedPhoneCanReadItsOwnEarlierNoteWithoutUnlockingTheApp() async throws {
        let closed = try Closed()
        let transfer = closed.transfer()
        let receipt = try await closed.download(transfer)
        defer { receipt.workspace.remove() }
        let identity = try #require(receipt.identity)
        #expect(identity.userID == closed.job.userID)
        #expect(identity.deviceID == closed.keys.id)
        #expect(identity.partnerID == nil && identity.coupleID == nil && identity.epochID == nil)
        #expect(receipt.unavailable == 0)
        let readable = try Data(contentsOf: #require(receipt.files.first))
        #expect(readable.contains(Data(closed.copy.marker.utf8)))
        #expect(!readable.contains(Data("p1.".utf8)))
        #expect(!readable.contains(Data(closed.secret.encryptionBytes.base64EncodedString().utf8)))
        try await transfer.recheck(receipt)
        #expect(throws: ContentProtectionError.locked) { try closed.copy.encryption.requireIdentity() }
    }

    @Test func aNewInstallationWithOnlySyncedRecoveryMaterialNeverRequestsKeys() async throws {
        let closed = try Closed()
        let other = EncryptionVault(user: closed.job.userID, storage: LifecycleStore())
        try other.save(closed.secret, for: #require(closed.job.ownerArchiveID), synchronized: true)
        let transfer = closed.transfer(storage: other) {
            Issue.record("The owner projection requires an existing device signing key")
            return closed.owner
        }
        let receipt = try await closed.download(transfer)
        defer { receipt.workspace.remove() }
        #expect(receipt.identity == nil && receipt.unavailable == 1 && receipt.needsRecovery)
        let readable = try Data(contentsOf: #require(receipt.files.first))
        #expect(readable.contains(Data("missing_key".utf8)))
        #expect(!readable.contains(Data(closed.copy.marker.utf8)))
        #expect(!readable.contains(Data("p1.".utf8)))
        #expect(try other.storage.names(synchronized: false).isEmpty)
    }

    @Test func revocationBeforeSharingInvalidatesAnAlreadyAssembledCopy() async throws {
        let closed = try Closed()
        let approved = Mutex(true)
        let transfer = closed.transfer { approved.withLock { $0 ? closed.owner : nil } }
        let receipt = try await closed.download(transfer)
        defer { receipt.workspace.remove() }
        approved.withLock { $0 = false }
        await #expect(throws: DataExportServiceError.notAvailable) { try await transfer.recheck(receipt) }
        let partial = try await closed.download(transfer)
        defer { partial.workspace.remove() }
        #expect(partial.identity == nil && partial.unavailable == 1 && partial.needsRecovery)
    }

    @Test func alteredBackupCannotBePresentedAsMissingContent() async throws {
        let closed = try Closed()
        var accounts = closed.owner.accounts
        accounts[1].backup = Data(repeating: 0, count: 32)
        let altered = EncryptionPerson(userID: closed.owner.userID, accounts: accounts, devices: closed.owner.devices)
        let transfer = closed.transfer { altered }
        await #expect(throws: DataExportServiceError.integrity) { try await closed.download(transfer) }
    }
}
