import Foundation
import ImageIO

/// Exercise the same HTTP client, credential checks and ZIP writer used in the app.
/// The caller constructs its clients exclusively from the disposable loopback deployment.
nonisolated enum ExportProof {
    typealias Row = [String: Any]

    static func run(client: PaeoniaConvexClient, marker: String) async throws {
        let requester = try client.encryption.requireIdentity().userID
        let requests = DataExportService(client: client, language: "nb")
        var job = try await requests.requestExport(includeFiles: true)
        let deadline = ContinuousClock.now + .seconds(90)
        while job.status == .preparing {
            guard ContinuousClock.now < deadline else { throw Proof.Failure(check: "export workpool timeout") }
            try await Task.sleep(for: .milliseconds(400))
            guard let latest = try await requests.loadExport(), latest.id == job.id else {
                throw Proof.Failure(check: "export scope changed")
            }
            job = latest
        }
        guard job.userID == requester, job.isReady(), job.fileCount > 0 else {
            throw Proof.Failure(check: "protected export not ready")
        }
        print("Independent export work finished for the new installation")
        let inspector = InspectTransport(marker: marker, partCount: job.partCount)
        let service = DataExportService(client: client, downloader: inspector)
        let receipt = try await service.downloadFiles(of: job) { _ in }
        defer { receipt.workspace.remove() }
        try await service.transfer(job).recheck(receipt)
        print("Independent export transfer finished and access was checked again")
        try inspect(receipt.files, marker: marker, user: requester)
        receipt.workspace.remove()
        guard !FileManager.default.fileExists(atPath: receipt.workspace.directory.path) else {
            throw Proof.Failure(check: "export cleanup")
        }
        let unit = job.partCount == 1 ? "part" : "parts"
        print("Independent ZIP reader verified \(job.partCount) \(unit), edited chat, note, story, image, partner exclusion and cleanup")
    }

    private struct InspectTransport: DataExportFileDownloading {
        let marker: String
        let partCount: Int

        func download(
            _ link: DataExportDownloadLink, proof: String, to directory: URL,
            onBytes: @escaping @Sendable (Int64) -> Void
        ) async throws -> URL {
            guard link.url.scheme == "http", link.url.host() == "127.0.0.1",
                  !link.url.absoluteString.contains(proof) else {
                throw Proof.Failure(check: "export origin or proof")
            }
            let transport = URLSessionDataExportDownloader()
            do {
                _ = try await transport.download(link, proof: "", to: directory) { _ in }
                throw Proof.Failure(check: "export accepted URL without proof")
            } catch DataExportServiceError.notAvailable {}
            let part = try await transport.download(link, proof: proof, to: directory, onBytes: onBytes)
            // Inspect decompressed rows before decryption. The production reader also verifies
            // the complete transfer against its authenticated SHA-256 before processing the part.
            try DataExportPart.read(part, link: link, partCount: partCount) { entry, input in
                if entry.kind == .media {
                    guard entry.path.hasSuffix(".bin") else { throw Proof.Failure(check: "clear export media") }
                    try input.readExport(count: entry.bytes) { _ in }
                } else if try entry.read(from: input).contains(Data(marker.utf8)) {
                    throw Proof.Failure(check: "plaintext in export transport")
                }
            }
            return part
        }
    }

    private static func inspect(_ files: [URL], marker: String, user: UUID) throws {
        var entries = [String: URL]()
        for zip in files {
            _ = try unzip(zip, ["-tqq"])
            let listing = try unzip(zip, ["-Z1"])
            guard let text = String(data: listing, encoding: .utf8) else { throw Proof.Failure(check: "ZIP names") }
            for name in text.split(separator: "\n").map(String.init) {
                try DataExportZIP.validate(name)
                guard entries.updateValue(zip, forKey: name) == nil else {
                    throw Proof.Failure(check: "duplicate file")
                }
            }
        }
        func rows(_ table: String) throws -> [Row] {
            try entries.flatMap { path, zip -> [Row] in
                guard path.hasSuffix(".json"), path.contains("/" + table) else { return [] }
                let bytes = try unzip(zip, ["-p"], path: path)
                guard !bytes.contains(Data("p1.".utf8)),
                      let rows = try JSONSerialization.jsonObject(with: bytes) as? [Row] else {
                    throw Proof.Failure(check: "readable export rows")
                }
                return rows
            }
        }
        let notes = try rows("couple_notes")
        let messages = try rows("thread_messages")
        guard messages.contains(where: { $0["body"] as? String == "edited-" + marker }),
              messages.allSatisfy({ $0["sender_user_id"] as? String == user.encryptionID &&
                  $0["body"] as? String != "partner-" + marker && $0["message_auth"] == nil }) else {
            throw Proof.Failure(check: "chat author export")
        }
        let stories = try rows("stories")
        let assets = try rows("media_assets")
        guard notes.allSatisfy({ $0["user_id"] as? String == user.encryptionID }),
              stories.allSatisfy({ $0["author_user_id"] as? String == user.encryptionID }),
              !notes.contains(where: { $0["text"] as? String == "other-" + marker }) else {
            throw Proof.Failure(check: "partner content in owner export")
        }
        let myNote = notes.contains { $0["text"] as? String == marker && $0["user_id"] as? String == user.encryptionID }
        guard myNote,
              let story = stories.first(where: { $0["caption"] as? String == marker }),
              let assetID = story["media_asset_id"] as? String,
              let asset = assets.first(where: { $0["id"] as? String == assetID }),
              asset["accessibility_text"] as? String == marker, asset["encrypted_descriptor"] == nil,
              let path = asset["file"] as? String, path.hasSuffix(".jpg"), let zip = entries[path] else {
            throw Proof.Failure(check: "export relationships")
        }
        let bytes = try unzip(zip, ["-p"], path: path)
        guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil), image.width == 20, image.height == 10 else {
            throw Proof.Failure(check: "export JPEG")
        }
    }

    private static func unzip(_ file: URL, _ options: [String], path: String? = nil) throws -> Data {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = URL(filePath: "/usr/bin/unzip")
        process.arguments = options + [file.path] + (path.map { [$0] } ?? [])
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        try process.run()
        let bytes = try pipe.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Proof.Failure(check: "independent ZIP validation") }
        return bytes
    }
}
