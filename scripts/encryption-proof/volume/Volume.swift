import CryptoKit
import Darwin
import Foundation
import ImageIO
import Synchronization

@main
nonisolated struct Volume {
    typealias Row = [String: Any]
    struct Failure: Error { let check: String }

    static let count = 500
    static let width = 1_440
    static let height = 1_080
    static let work = URL(filePath: CommandLine.arguments[0]).deletingLastPathComponent()
        .appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let pair = EncryptionFixture.Pair()
    let encryption = PaeoniaEncryption.inMemory()
    let exportID = UUID()
    let scope = SHA256.hash(data: Data(UUID().uuidString.utf8)).paeoniaHexString

    static func main() async {
        do {
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: work) }
            let test = Self()
            try test.generate()
            for damaged in [false, true] { try await test.run(damaged: damaged) }
        } catch {
            FileHandle.standardError.write(Data("Export rehearsal failed. \(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    // Deterministic texture gives each JPEG different pixels and keeps the file large
    // enough to exercise rollback after a successful first authenticated segment.
    static func image(_ number: Int) throws -> Data {
        var seed = UInt32(number)
        var pixels = Data(count: width * height * 4)
        pixels.withUnsafeMutableBytes { raw in
            let buffer = raw.bindMemory(to: UInt32.self)
            for index in buffer.indices {
                seed = seed &* 1_664_525 &+ 1_013_904_223
                buffer[index] = seed
            }
        }
        let data = NSMutableData()
        guard let provider = CGDataProvider(data: pixels as CFData),
              let image = CGImage(
                  width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4,
                  space: CGColorSpaceCreateDeviceRGB(),
                  bitmapInfo: .init(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue),
                  provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
              ),
              let destination = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil)
        else { throw Failure(check: "JPEG setup") }
        let options = [kCGImageDestinationLossyCompressionQuality: 0.9]
        CGImageDestinationAddImage(destination, image, options as CFDictionary)
        guard CGImageDestinationFinalize(destination), data.length > 1_048_576 else {
            throw Failure(check: "expected a multi-segment JPEG")
        }
        return data as Data
    }

    func generate() throws {
        encryption.install(pair.session(for: pair.alice))
        let rows = try (1...Self.count).map { number in try autoreleasepool { try record(number) } }
        let fixture: Row = [
            "user_id": pair.alice.id.encryptionID, "export_id": exportID.encryptionID,
            "scope_hash": scope, "width": Self.width, "height": Self.height, "rows": rows
        ]
        try JSONSerialization.data(withJSONObject: fixture).write(to: Self.work.appending(path: "fixture.json"))
        // The author should still be able to export after separation with only their own archive.
        let owner = pair.alice
        encryption.install(EncryptionSession(
            identity: .init(userID: owner.id, deviceID: owner.device, coupleID: nil, partnerID: nil, epochID: nil),
            archiveID: owner.archive, archiveKey: owner.key, signingKey: owner.signing,
            archives: [owner.archive: owner.key], epochs: [:], signers: [owner.device: owner.signer]
        ))
    }

    private func record(_ number: Int) throws -> Row {
        let item = MediaFileIdentity(
            id: UUID(), ownerUserID: pair.alice.id, parentID: UUID(), reserveOperationID: UUID(),
            purpose: "thread_media", mediaType: "image"
        )
        let bytes = try Self.image(number)
        let upload = try EncryptedMedia.seal(
            bytes, metadata: .init(
                mimeType: "image/jpeg", fileExtension: "jpg", width: Self.width, height: Self.height
            ),
            item: item, audience: .gated, encryption: encryption
        )
        try upload.data.write(to: Self.work.appending(path: item.id.encryptionID))
        let revision = UUID().encryptionID
        let binding = ContentBinding("thread_body", object: item.parentID.encryptionID, revision: revision)
        let message = [
            "id": item.parentID.encryptionID, "couple_id": pair.couple.encryptionID,
            "sender_user_id": pair.alice.id.encryptionID,
            "body_revision": revision, "sealed_body": try encryption.sealText("Bilde \(number) 🌸", for: binding)
        ]
        let encoded = try JSONEncoder().encode(upload.reference)
        guard var asset = try JSONSerialization.jsonObject(with: encoded) as? Row else { throw Failure(check: "media") }
        for field in ["id", "reserved_parent_id", "owner_user_id", "reserved_by_client_operation_id"] {
            asset[field] = (asset[field] as? String)?.lowercased()
        }
        asset["couple_id"] = pair.couple.encryptionID
        asset["reserved_parent_kind"] = "thread_message_media"
        asset["file"] = "files/chat-media/2026-12-14_\(item.id.encryptionID).bin"
        asset["upload_status"] = "finalized"
        asset["storage_delete_status"] = "none"
        asset["accessibility_text"] = try MediaDescriptionProtection.seal(
            "Mønster \(number)", object: item.id, revision: UUID(), encryption: encryption
        )
        var row: Row = ["asset": asset, "message": message, "digest": SHA256.hash(data: bytes).paeoniaHexString]
        if number == Self.count { row["damaged"] = try damagedReference(upload) }
        return row
    }

    private func damagedReference(_ upload: EncryptedMedia.Upload) throws -> Row {
        // Keep every outer digest and signature valid so only the final stream tag fails.
        var bytes = upload.data
        bytes[bytes.count - 1] ^= 1
        try bytes.write(to: Self.work.appending(path: "damaged"))
        let reference = upload.reference
        let descriptor = try encryption.openForExport(reference.encryptedDescriptor, requester: pair.alice.id)
        let digest = SHA256.hash(data: bytes).paeoniaHexString
        let binding = reference.item.binding(byteSize: bytes.count, sha256: digest, audience: .gated)
        return ["sha256": digest, "encrypted_descriptor": try encryption.sealEphemeral(descriptor, for: binding)]
    }

    private func archive(_ mode: String, damaged: Bool, workspace: URL = work) throws {
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/env")
        process.arguments = ["python3", CommandLine.arguments[1], mode, Self.work.path, damaged ? "damaged" : "clean",
                             workspace.path]
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Failure(check: mode) }
    }

    private func run(damaged: Bool) async throws {
        try archive("prepare", damaged: damaged)
        let encoded = try Data(contentsOf: Self.work.appending(path: "links.json"))
        let links = try JSONDecoder().decode([DataExportDownloadLink].self, from: encoded)
        let job = DataExport(
            id: exportID, userID: pair.alice.id, deviceAssembly: true, status: .ready, progress: 1, includesFiles: true,
            readyAt: nil, expiresAt: .distantFuture, partCount: links.count,
            byteSize: links.reduce(0) { $0 + $1.byteSize }, rowCount: Self.count * 3,
            fileCount: Self.count, skippedFileCount: 0
        )
        let downloader = LocalParts()
        let transfer = DataExportTransfer(export: job, encryption: encryption, downloader: downloader, current: { job })
        let started = ContinuousClock.now
        let receipt = try await transfer.download(links: links, proof: UUID().uuidString) { _ in }
        let latency = ContinuousClock.now - started
        defer { receipt.workspace.remove() }
        var usage = rusage()
        guard getrusage(RUSAGE_SELF, &usage) == 0, receipt.unavailable == (damaged ? 1 : 0), !receipt.needsRecovery,
              receipt.files.map(\.lastPathComponent) == links.map(\.fileName),
              !FileManager.default.fileExists(atPath: receipt.workspace.staging.path)
        else { throw Failure(check: "receipt or staging cleanup") }
        // With no suspension between downloads, retaining the digest chunks costs the entire transfer.
        guard Int64(usage.ru_maxrss) < job.byteSize / 2 else {
            throw Failure(check: "RSS \(usage.ru_maxrss) bytes reached half the \(job.byteSize)-byte transfer")
        }
        try await transfer.recheck(receipt)
        try archive("verify", damaged: damaged, workspace: receipt.workspace.directory)
        receipt.workspace.remove()
        guard !FileManager.default.fileExists(atPath: receipt.workspace.directory.path) else {
            throw Failure(check: "workspace cleanup")
        }
        let peak = downloader.peak.withLock { $0 }
        let summary = """
        PASS \(links.count) local parts, \(job.byteSize) transport bytes, \(latency), cleanup verified
        Process peak RSS \(usage.ru_maxrss) bytes including generation
        Max staging at part arrival \(peak.staged) bytes, max excluding current part \(peak.metadata) bytes

        """
        FileHandle.standardOutput.write(Data(summary.utf8))
    }
}

private nonisolated final class LocalParts: DataExportFileDownloading {
    let peak = Mutex((staged: 0, metadata: 0))

    func download(
        _ link: DataExportDownloadLink, proof: String, to directory: URL, onBytes: @escaping @Sendable (Int64) -> Void
    ) throws -> URL {
        let path = Volume.work.appending(path: "part-\(link.partNumber)")
        guard link.url == path else { throw Volume.Failure(check: "unexpected fixture path") }
        let file = directory.appending(path: UUID().uuidString)
        try FileManager.default.moveItem(at: path, to: file)
        let contents = try FileManager.default.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: [.fileSizeKey]
        )
        let size = try contents.reduce(0) { sum, url in
            guard let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize else {
                throw Volume.Failure(check: "staged file size")
            }
            return sum + size
        }
        peak.withLock {
            $0.staged = max($0.staged, size)
            $0.metadata = max($0.metadata, size - Int(link.byteSize))
        }
        onBytes(link.byteSize)
        return file
    }
}
