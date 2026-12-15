import CryptoKit
import Foundation

/// Consumes one transport part at a time and only keeps one bounded JSON chunk in memory.
/// Nothing leaves the protected workspace until all parts, references and scopes agree.
nonisolated final class DataExportAssembly {
    private let export: DataExport
    private let workspace: DataExportWorkspace
    private let rows: DataExportRows
    private var manifest: DataExportManifest
    private var files = [URL]()
    private var firstPart: DataExportZIP?
    private var mediaIndexes = [(resume: () throws -> DataExportZIP, chunks: [MediaIndex])]()
    private var missing = [String: [String: [String: Int]]]()
    private var unavailable = 0

    init(export: DataExport, names: [String], workspace: DataExportWorkspace, encryption: PaeoniaEncryption) {
        self.export = export
        self.workspace = workspace
        manifest = DataExportManifest(export: export, parts: names)
        let media = DataExportMedia(workspace: workspace, export: export, encryption: encryption)
        rows = DataExportRows(requester: export.userID, encryption: encryption, media: media)
    }

    func append(_ url: URL, link: DataExportDownloadLink) throws {
        let destination = workspace.directory.appending(path: link.fileName)
        let zip = try DataExportZIP(url: destination)
        var indexes = [MediaIndex]()
        try DataExportPart.read(url, link: link, partCount: export.partCount) { entry, input in
            try autoreleasepool {
                switch entry.kind {
                case .index:
                    let data = try entry.read(from: input)
                    guard link.partNumber == 1 else { throw DataExportServiceError.integrity }
                    try manifest.checkIndex(path: entry.path, data: data)
                    if entry.path == "README.md" { try zip.add(data, path: entry.path) }
                case .rows:
                    let data = try entry.read(from: input)
                    try addRows(data, path: entry.path, name: link.fileName, zip: zip, indexes: &indexes)
                case .media:
                    try rows.media.include(entry, from: input, in: zip)
                }
            }
        }
        if files.isEmpty {
            firstPart = zip
            if !indexes.isEmpty { mediaIndexes.append(({ zip }, indexes)) }
        } else if !indexes.isEmpty {
            mediaIndexes.append((try zip.resumeLater(), indexes))
        } else {
            try zip.finish()
        }
        files.append(destination)
    }

    private func addRows(
        _ data: Data, path: String, name: String, zip: DataExportZIP, indexes: inout [MediaIndex]
    ) throws {
        guard var records = try JSONSerialization.jsonObject(with: data) as? [DataExportRows.Row] else {
            throw DataExportServiceError.integrity
        }
        let table = try manifest.accept(path, zip: name, count: records.count)
        for index in records.indices {
            try Task.checkCancellation()
            records[index] = try record(records[index], table: table, path: path)
        }
        let plain = try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
        if table == "media_assets", records.contains(where: { $0["file"] is String }) {
            indexes.append(try MediaIndex(plain, path: path, staging: workspace.staging))
        } else {
            try zip.add(plain, path: path)
        }
    }

    private func record(_ source: DataExportRows.Row, table: String, path: String) throws -> DataExportRows.Row {
        var input = source
        var fields = [String: [String]]()
        if let raw = input.removeValue(forKey: "unavailable_fields") {
            guard let older = raw as? [String] else { throw DataExportServiceError.integrity }
            fields["older_format"] = older
        }
        var opened = try rows.readable(input, table: table) { gap in
            fields[gap.reason.rawValue, default: []].append(gap.field)
        }
        if !fields.isEmpty {
            opened["unavailable_fields"] = fields
            for (reason, names) in fields {
                for name in names {
                    missing[reason, default: [:]][path, default: [:]][name, default: 0] += 1
                    unavailable += 1
                }
            }
        }
        return opened
    }

    private func finishMediaIndexes() throws {
        for index in mediaIndexes {
            let zip = try index.resume()
            for chunk in index.chunks {
                try Task.checkCancellation()
                try autoreleasepool {
                    let data = try chunk.read()
                    let verified = try removeFailedFiles(data, path: chunk.path)
                    try zip.add(verified, path: chunk.path)
                }
            }
            if zip !== firstPart { try zip.finish() }
        }
    }

    private func removeFailedFiles(_ data: Data, path: String) throws -> Data {
        guard rows.media.hasFailedFiles else { return data }
        guard var records = try JSONSerialization.jsonObject(with: data) as? [DataExportRows.Row] else {
            throw DataExportServiceError.integrity
        }
        let reason = DataExportGap.Reason.verificationFailed.rawValue
        for index in records.indices where rows.media.removeFailedFile(&records[index]) {
            var fields = records[index]["unavailable_fields"] as? [String: [String]] ?? [:]
            fields[reason, default: []].append("file")
            records[index]["unavailable_fields"] = fields
            missing[reason, default: [:]][path, default: [:]]["file", default: 0] += 1
            unavailable += 1
        }
        return try JSONSerialization.data(withJSONObject: records, options: [.prettyPrinted, .sortedKeys])
    }

    func finish(identity: EncryptionIdentity?, generation: UInt64) throws -> DataExportReceipt {
        guard files.count == export.partCount, let firstPart else { throw DataExportServiceError.integrity }
        try finishMediaIndexes()
        let data = try manifest.finish(included: rows.media.finish())
        try firstPart.add(data, path: "manifest.json")
        if !missing.isEmpty {
            let gaps = try JSONSerialization.data(withJSONObject: missing, options: [.prettyPrinted, .sortedKeys])
            try firstPart.add(gaps, path: "unavailable.json")
        }
        try firstPart.finish()
        try FileManager.default.removeItem(at: workspace.staging)
        return DataExportReceipt(
            export: export, workspace: workspace, files: files, unavailable: unavailable,
            needsRecovery: missing["missing_key"] != nil, identity: identity, generation: generation
        )
    }
}

/// File bytes can arrive several parts after their index. Keep only a sealed copy of each
/// provisional index in the workspace until all files have been checked.
private nonisolated struct MediaIndex {
    let path: String
    private let file: URL
    private let key = SymmetricKey(size: .bits256)

    init(_ data: Data, path: String, staging: URL) throws {
        self.path = path
        file = staging.appending(path: UUID().uuidString + ".index")
        guard let bytes = try AES.GCM.seal(data, using: key).combined else {
            throw DataExportServiceError.integrity
        }
        try bytes.write(to: file, options: DataExportWorkspace.writeOptions)
    }

    func read() throws -> Data {
        let box = try AES.GCM.SealedBox(combined: Data(contentsOf: file))
        let data = try AES.GCM.open(box, using: key)
        try FileManager.default.removeItem(at: file)
        return data
    }
}
