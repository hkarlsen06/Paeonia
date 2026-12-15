import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp

nonisolated struct DataExportTransferTests {
    @Test func readMyNoteWithMyArchiveAfterSeparation() async throws {
        let fixture = DataExportFixture()
        let note = try fixture.note()
        let part = try fixture.part([note])
        let me = fixture.pair.alice
        let separated = EncryptionSession(
            identity: .init(userID: me.id, deviceID: me.device, coupleID: nil, partnerID: nil, epochID: nil),
            archiveID: me.archive, archiveKey: me.key, signingKey: me.signing,
            archives: [me.archive: me.key], epochs: [:], signers: [me.device: me.signer]
        )
        fixture.encryption.install(separated)
        let receipt = try await fixture.download(part)
        #expect(receipt.unavailable == 0)
        let file = try #require(receipt.files.first)
        let bytes = try Data(contentsOf: file)
        #expect(bytes.starts(with: [80, 75, 3, 4]))
        #expect(bytes.contains(Data(fixture.marker.utf8)))
        #expect(!bytes.contains(Data("p1.".utf8)))
        #expect(!bytes.contains(Data("text_revision".utf8)))
        #expect(!bytes.contains(Data(me.key.encryptionBytes.base64EncodedString().utf8)))
        #expect(!FileManager.default.fileExists(atPath: receipt.workspace.staging.path))
        #if os(macOS)
        let directory = receipt.workspace.directory
        let attributes = try FileManager.default.attributesOfItem(atPath: directory.path)
        #expect(attributes[.posixPermissions] as? Int == 0o700)
        #else
        #expect(DataExportWorkspace.writeOptions.contains(.completeFileProtection))
        #endif
        #expect(DataExportWorkspace.writeOptions.contains(.withoutOverwriting))
        for path in [file, receipt.workspace.directory] {
            let properties = try path.resourceValues(forKeys: [.isExcludedFromBackupKey])
            #expect(properties.isExcludedFromBackup == true)
        }
        receipt.workspace.remove()
        #expect(!FileManager.default.fileExists(atPath: file.path))
    }

    #if os(iOS) && !targetEnvironment(simulator)
    @Test("Physical iOS device protects the workspace, staged download and readable ZIP")
    func completeFileProtectionOnPhysicalDevice() async throws {
        let fixture = DataExportFixture()
        let part = try fixture.part([fixture.note()])
        let receipt = try await fixture.download(part)
        defer { receipt.workspace.remove() }
        let file = try #require(receipt.files.first)
        let workspace = try DataExportWorkspace()
        defer { workspace.remove() }
        let staged = workspace.staging.appending(path: "part")
        try part.write(to: staged)
        try DataExportWorkspace.protect(staged)
        for item in [workspace.directory, workspace.staging, staged, receipt.workspace.directory, file] {
            let properties = try item.resourceValues(forKeys: [.fileProtectionKey, .isExcludedFromBackupKey])
            #expect(properties.fileProtection == .complete)
            #expect(properties.isExcludedFromBackup == true)
        }
    }
    #endif

    @Test func lockedDeviceKeepsMetadataAndExplainsTheGap() async throws {
        let fixture = DataExportFixture()
        let part = try fixture.part([fixture.note()])
        fixture.encryption.lock()
        let receipt = try await fixture.download(part)
        let bytes = try Data(contentsOf: #require(receipt.files.first))
        #expect(receipt.unavailable == 1)
        #expect(receipt.needsRecovery)
        #expect(bytes.contains(Data("unavailable_fields".utf8)))
        #expect(bytes.contains(Data("missing_key".utf8)))
        #expect(bytes.contains(Data(fixture.userID.utf8)))
        #expect(bytes.contains(Data("unavailable.json".utf8)))
        #expect(!bytes.contains(Data(fixture.marker.utf8)))
        #expect(!bytes.contains(Data("p1.".utf8)))
    }

    @Test func olderFormatIsDistinctFromKeyLoss() async throws {
        let fixture = DataExportFixture()
        let row: DataExportFixture.Row = ["user_id": fixture.userID, "unavailable_fields": ["text"]]
        let part = try fixture.part([row])
        let receipt = try await fixture.download(part)
        let bytes = try Data(contentsOf: #require(receipt.files.first))
        #expect(receipt.unavailable == 1)
        #expect(!receipt.needsRecovery)
        #expect(bytes.contains(Data("older_format".utf8)))
        #expect(bytes.contains(Data("unavailable_fields".utf8)))
        #expect(!bytes.contains(Data("missing_key".utf8)))
    }

    @Test func refusesTamperingAndMismatchedManifestEvenWhenTransportHashMatches() async throws {
        let fixture = DataExportFixture()
        let note = try fixture.note()
        let valid = try fixture.part([note])
        var altered = valid
        altered[altered.count - 2] ^= 1
        await #expect(throws: DataExportServiceError.integrity) {
            try await fixture.download(altered, link: fixture.link(valid))
        }
        for part in [
            try fixture.part([note], indexUser: fixture.pair.bob.id),
            try fixture.part([note], count: 2)
        ] {
            await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(part) }
        }
    }

    @Test func badSignatureLeavesOnlyTheAffectedFieldUnavailable() async throws {
        let fixture = DataExportFixture()
        var damaged = try fixture.note()
        damaged["text"] = try fixture.badSignature(damaged["text"])
        let part = try fixture.part([fixture.note("before"), damaged, fixture.note("after")])
        let receipt = try await fixture.download(part, rows: 3)
        let zip = try Data(contentsOf: #require(receipt.files.first))
        #expect(receipt.unavailable == 1)
        #expect(!receipt.needsRecovery)
        #expect(zip.contains(Data("before".utf8)))
        #expect(zip.contains(Data("after".utf8)))
        #expect(zip.contains(Data("unavailable_fields".utf8)))
        #expect(zip.contains(Data("unavailable.json".utf8)))
        #expect(zip.contains(Data("verification_failed".utf8)))
        #expect(!zip.contains(Data("missing_key".utf8)))
        #expect(!zip.contains(Data(fixture.marker.utf8)))
        #expect(!zip.contains(Data("p1.".utf8)))
        damaged["user_id"] = fixture.pair.bob.id.encryptionID
        let invalid = try fixture.part([damaged])
        await #expect(throws: DataExportServiceError.integrity) { try await fixture.download(invalid) }
    }

    @Test func rejectsCrossAccountAndTraversal() async throws {
        let fixture = DataExportFixture()
        let part = try fixture.part([fixture.note()])
        await #expect(throws: DataExportServiceError.integrity) {
            try await fixture.download(part, link: fixture.link(part, filename: "../steal.zip"))
        }
        fixture.encryption.install(fixture.pair.session(for: fixture.pair.bob))
        await #expect(throws: DataExportServiceError.notAvailable) { try await fixture.download(part) }
        for path in ["../secrets", "/root", "folder/../../secret", "folder\\foo", "foo//bar"] {
            #expect(throws: DataExportServiceError.integrity) { try DataExportZIP.validate(path) }
        }
    }

    @Test func aNewCopyCannotAuthorizeSharingAnEarlierReceipt() async throws {
        let fixture = DataExportFixture()
        let bytes = try fixture.part([fixture.note()])
        let receipt = try await fixture.download(bytes)
        let earlier = fixture.transfer(bytes)
        try await earlier.recheck(receipt)
        let replacement = fixture.export(length: bytes.count, expires: .now.addingTimeInterval(3_600))
        let newer = DataExportTransfer(
            export: replacement, encryption: fixture.encryption,
            downloader: earlier.downloader, current: { replacement }
        )
        await #expect(throws: DataExportServiceError.notAvailable) { try await newer.recheck(receipt) }
    }

    @Test func lockingEvenBrieflyInvalidatesAssemblyAndWaitingCopies() async throws {
        let fixture = DataExportFixture()
        let bytes = try fixture.part([fixture.note()])
        let active = fixture.pair.session(for: fixture.pair.alice)
        let receipt = try await fixture.download(bytes)
        let keys = fixture.encryption
        let transfer = fixture.transfer(bytes, using: DataExportFixture.TestDownload(
            bytes: bytes, beforeDownload: { _ in
                keys.lock()
                keys.install(active)
            }
        ))
        await #expect(throws: DataExportServiceError.notAvailable) {
            try await transfer.download(links: [fixture.link(bytes)], proof: fixture.proof) { _ in }
        }
        await #expect(throws: DataExportServiceError.notAvailable) { try await transfer.recheck(receipt) }
        let current = try await fixture.download(bytes)
        try await transfer.recheck(current)
        #expect(current.unavailable == 0)
    }

    @Test func revokedDuringDownloadOrWhileWaitingToShare() async throws {
        let fixture = DataExportFixture()
        let bytes = try fixture.part([fixture.note()])
        let receipt = try await fixture.download(bytes)
        let stale = DataExportTransfer(
            export: fixture.export(length: bytes.count), encryption: fixture.encryption,
            downloader: DataExportFixture.TestDownload(bytes: bytes), current: { nil }
        )
        await #expect(throws: DataExportServiceError.notAvailable) {
            try await stale.download(links: [fixture.link(bytes)], proof: fixture.proof) { _ in }
        }
        await #expect(throws: DataExportServiceError.notAvailable) { try await stale.recheck(receipt) }
        fixture.encryption.lock()
        await #expect(throws: DataExportServiceError.notAvailable) {
            try await fixture.transfer(bytes).recheck(receipt)
        }
        #expect(!fixture.export(length: bytes.count, expires: .distantPast).isReady())
    }

    @Test func renewsExpiredLinksOnlyForTheSameBytesAndScope() async throws {
        let fixture = DataExportFixture()
        let bytes = try fixture.part([fixture.note()])
        let stale = try fixture.link(bytes, expiry: .distantPast)
        let fresh = try fixture.link(bytes)
        let dishonest = try fixture.link(Data(repeating: 0, count: bytes.count))
        let transfer = fixture.transfer(bytes)
        await #expect(throws: DataExportServiceError.notAvailable) {
            try await transfer.download(links: [stale], proof: fixture.proof) { _ in }
        }
        await #expect(throws: DataExportServiceError.integrity) {
            try await transfer.download(links: [stale], proof: fixture.proof, renew: { [dishonest] }) { _ in }
        }
        let receipt = try await transfer.download(links: [stale], proof: fixture.proof, renew: { [fresh] }) { _ in }
        #expect(receipt.files.count == 1)
        receipt.workspace.remove()
        await #expect(throws: DataExportServiceError.notAvailable) { try await transfer.recheck(receipt) }
    }

    @Test func refusesProofDisclosureToAnotherOrigin() throws {
        for text in [
            "http://actions.paeonia.no/data-export", "https://actions.paeonia.no.example.com/data-export",
            "https://user@actions.paeonia.no/data-export", "https://actions.paeonia.no/media",
            "http://192.168.example.com:3500/data-export", "https://actions.paeonia.no:8080/data-export"
        ] {
            let url = try #require(URL(string: text))
            #expect(throws: DataExportServiceError.integrity) { try URLSessionDataExportDownloader.request(url: url) }
        }
        let canonical = try #require(URL(string: "https://actions.paeonia.no/data-export?sig=fixture"))
        let request = try URLSessionDataExportDownloader.request(url: canonical)
        #expect(request.url == canonical)
    }

    @Test func lowStorageAndCancellationLeaveNoPartialFile() async throws {
        let fixture = DataExportFixture()
        let bytes = try fixture.part([fixture.note()])
        for cancelled in [true, false] {
            let staged = Mutex<URL?>(nil)
            let downloader = DataExportFixture.TestDownload(bytes: bytes) { url in
                staged.withLock { $0 = url.deletingLastPathComponent().deletingLastPathComponent() }
                try Data("partial".utf8).write(to: url)
                if cancelled { throw CancellationError() }
                throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOSPC))
            }
            do {
                _ = try await fixture.transfer(bytes, using: downloader).download(
                    links: [fixture.link(bytes)], proof: fixture.proof
                ) { _ in }
                Issue.record("Unexpected success")
            } catch {
                if cancelled { #expect(error is CancellationError) }
                else { #expect(error as? DataExportServiceError == .diskFull) }
            }
            let directory = try #require(staged.withLock { $0 })
            #expect(!FileManager.default.fileExists(atPath: directory.path))
        }
    }
}
