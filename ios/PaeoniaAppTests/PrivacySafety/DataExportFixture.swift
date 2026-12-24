import CryptoKit
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

nonisolated struct DataExportFixture {
    typealias Row = [String: Any]
    let pair = EncryptionFixture.Pair()
    let encryption: PaeoniaEncryption
    let exportID = UUID()
    let revision = UUID()
    let marker = "private-\(UUID())"
    let scope = SHA256.hash(data: Data(UUID().uuidString.utf8)).paeoniaHexString
    let proof = SymmetricKey(size: .bits256).encryptionBytes.paeoniaHexString
    let name = "Paeonia-my-data-2026-12-10.zip"

    init() {
        let directory = URL.temporaryDirectory.appending(path: UUID().uuidString)
        encryption = PaeoniaEncryption(retries: ContentRetryStore(directory: directory))
        encryption.install(pair.session(for: pair.alice))
    }

    var userID: String { pair.alice.id.encryptionID }

    func note(_ value: String? = nil) throws -> Row {
        let binding = ContentBinding("note", object: userID, revision: revision.encryptionID)
        let wire = try encryption.sealEphemeral(Data((value ?? marker).utf8), for: binding)
        return [
            "user_id": userID, "couple_id": pair.couple.encryptionID,
            "text": wire, "text_revision": revision.encryptionID
        ]
    }

    func export(
        length: Int, files: Int = 0, rows: Int = 1, expires: Date = .distantFuture, parts: Int = 1
    ) -> DataExport {
        DataExport(
            id: exportID, userID: pair.alice.id, deviceAssembly: true, status: .ready,
            progress: 1, includesFiles: true, readyAt: nil, expiresAt: expires,
            partCount: parts, byteSize: Int64(length), rowCount: rows, fileCount: files, skippedFileCount: 0
        )
    }

    func link(
        _ bytes: Data, filename: String? = nil, expiry: Date = .distantFuture, number: Int = 1
    ) throws -> DataExportDownloadLink {
        DataExportDownloadLink(
            exportID: exportID, userID: pair.alice.id, scopeHash: scope,
            sha256: SHA256.hash(data: bytes).paeoniaHexString, partNumber: number, fileName: filename ?? name,
            byteSize: Int64(bytes.count),
            url: try #require(URL(string: "https://actions.paeonia.no/data-export")), expiresAt: expiry
        )
    }

    /// Stored DEFLATE blocks keep test construction independent of the production inflater.
    private func block(_ data: Data) -> Data {
        var output = Data()
        var remaining = data
        while !remaining.isEmpty {
            let piece = remaining.prefix(Int(UInt16.max))
            let count = UInt16(piece.count)
            output.append(piece.count == remaining.count ? 1 : 0)
            withUnsafeBytes(of: count.littleEndian) { output.append(contentsOf: $0) }
            withUnsafeBytes(of: ~count.littleEndian) { output.append(contentsOf: $0) }
            output.append(piece)
            remaining = remaining.dropFirst(piece.count)
        }
        return output
    }

    typealias Media = (path: String, bytes: Data)
    private struct Entry {
        let path: String
        let kind: String
        let bytes: Data
        let size: Int?
    }

    func part(
        _ records: [Row], table: String = "couple_notes",
        media: Media? = nil, indexUser: UUID? = nil, count: Int? = nil
    ) throws -> Data {
        let entries = try entries(records, table: table, files: media.map { [$0] } ?? [], user: indexUser, count: count)
        return try container(entries, number: 1, total: 1)
    }

    private func entries(
        _ records: [Row], table: String, files: [Media], user: UUID? = nil, count: Int? = nil, names: [String]? = nil
    ) throws -> [Entry] {
        let path = "data/\(table).json"
        let index: Row = [
            "format": "paeonia-data-export", "format_version": 3,
            "export_id": exportID.encryptionID, "user_id": user?.encryptionID ?? userID,
            "includes_files": true, "zip_files": names ?? [name],
            "media_files": ["included": files.count, "left_out": 0],
            "files": [["path": path, "zip_file": names?[1] ?? name, "table": table, "entries": count ?? records.count]]
        ]
        let payload = try JSONSerialization.data(withJSONObject: records)
        let indexData = try JSONSerialization.data(withJSONObject: index)
        let items: [Entry] = [
            Entry(path: "README.md", kind: "index", bytes: Data("Your copy".utf8), size: nil),
            Entry(path: "manifest.json", kind: "index", bytes: indexData, size: nil),
            Entry(path: path, kind: "rows", bytes: block(payload), size: payload.count)
        ]
        return items + files.map { Entry(path: $0.path, kind: "media", bytes: $0.bytes, size: nil) }
    }

    private func container(_ items: [Entry], number: Int, total: Int) throws -> Data {
        var body = Data()
        var entries = [Row]()
        for item in items {
            let count = item.bytes.count
            entries.append(["path": item.path, "kind": item.kind, "bytes": count, "size": item.size ?? count])
            body.append(item.bytes)
        }
        let header = try JSONSerialization.data(withJSONObject: [
            "version": 3, "export_id": exportID.encryptionID, "user_id": userID,
            "scope_hash": scope, "part_number": number, "part_count": total, "entries": entries
        ])
        return withUnsafeBytes(of: UInt32(header.count).bigEndian) { Data($0) } + header + body
    }

    /// Separate the manifest, index and files so a late failure must update an earlier part.
    func drawings(_ rows: [Row], files: [Media], split: Bool) async throws -> DataExportReceipt {
        let names = (1...3).map { "Paeonia-my-data-2026-12-10-part-\($0)-of-3.zip" }
        let items = try entries(rows, table: "media_assets", files: files, names: split ? names : nil)
        guard split else {
            let bytes = try container(items, number: 1, total: 1)
            return try await download(bytes, files: files.count, rows: rows.count)
        }
        let groups = [items.prefix(2), items[2...2], items.dropFirst(3)]
        let parts = try groups.enumerated().map { try container(Array($1), number: $0 + 1, total: 3) }
        let links = try parts.enumerated().map { try link($1, filename: names[$0], number: $0 + 1) }
        let export = export(length: parts.reduce(0) { $0 + $1.count }, files: files.count, rows: rows.count, parts: 3)
        let transfer = DataExportTransfer(
            export: export, encryption: encryption, downloader: TestDownload(bytes: parts[0], parts: parts),
            current: { export }
        )
        return try await transfer.download(links: links, proof: proof) { _ in }
    }

    func badSignature(_ wire: Any?) throws -> String {
        var parts = try #require(wire as? String).components(separatedBy: ".")
        try #require(parts.count == 14)
        parts[13] = Data(repeating: 0, count: 64).base64EncodedString()
        return parts.joined(separator: ".")
    }

    func reader(workspace: DataExportWorkspace) -> DataExportRows {
        let media = DataExportMedia(workspace: workspace, export: export(length: 0), encryption: encryption)
        return DataExportRows(requester: pair.alice.id, encryption: encryption, media: media)
    }

    func transfer(
        _ bytes: Data, files: Int = 0, rows: Int = 1, using downloader: (any DataExportFileDownloading)? = nil
    ) -> DataExportTransfer {
        let export = export(length: bytes.count, files: files, rows: rows)
        return DataExportTransfer(
            export: export, encryption: encryption, downloader: downloader ?? TestDownload(bytes: bytes),
            current: { export }
        )
    }

    func download(
        _ bytes: Data, files: Int = 0, rows: Int = 1, link: DataExportDownloadLink? = nil
    ) async throws -> DataExportReceipt {
        try await transfer(bytes, files: files, rows: rows).download(
            links: [link ?? self.link(bytes)], proof: proof
        ) { _ in }
    }

    struct TestDownload: DataExportFileDownloading {
        let bytes: Data
        var parts: [Data] = []
        var beforeDownload: @Sendable (URL) throws -> Void = { _ in }

        func download(
            _ link: DataExportDownloadLink, proof: String, to directory: URL,
            onBytes: @escaping @Sendable (Int64) -> Void
        ) throws -> URL {
            let url = directory.appending(path: UUID().uuidString)
            try beforeDownload(url)
            let bytes = parts.isEmpty ? self.bytes : parts[link.partNumber - 1]
            try bytes.write(to: url)
            onBytes(Int64(bytes.count))
            return url
        }
    }
}
