import Foundation

/// Check the requested identity, every part name, table placement and row count.
nonisolated struct DataExportManifest {
    private struct Index: Decodable {
        let format: String
        let formatVersion: Int
        let exportID: UUID
        let userID: UUID
        let includesFiles: Bool
        let zipFiles: [String]
        let files: [Table]

        enum CodingKeys: String, CodingKey {
            case format
            case formatVersion = "format_version"
            case exportID = "export_id"
            case userID = "user_id"
            case includesFiles = "includes_files"
            case zipFiles = "zip_files"
            case files
        }
    }

    private struct Table: Decodable {
        let path: String
        let zipFile: String
        let table: String
        let entries: Int

        enum CodingKeys: String, CodingKey {
            case path
            case zipFile = "zip_file"
            case table
            case entries
        }

        func validate() throws {
            try DataExportZIP.validate(path)
            let components = path.split(separator: "/")
            guard components.count == 2, let name = components.last,
                  name.hasSuffix(".json"), name.hasPrefix(table), entries > 0,
                  table.wholeMatch(of: /[a-z0-9_]+/) != nil else {
                throw DataExportServiceError.integrity
            }
            let suffix = name.dropFirst(table.count).dropLast(5)
            guard suffix.isEmpty || suffix.wholeMatch(of: /-[0-9]{3,}/) != nil else {
                throw DataExportServiceError.integrity
            }
        }
    }

    private let export: DataExport
    private let parts: [String]
    private var hasReadme = false
    private var indexData: Data?
    private var pending = [String: Table]()

    init(export: DataExport, parts: [String]) {
        self.export = export
        self.parts = parts
    }

    mutating func checkIndex(path: String, data: Data) throws {
        if path == "README.md", !hasReadme, !data.isEmpty {
            hasReadme = true
            return
        }
        guard path == "manifest.json", indexData == nil else { throw DataExportServiceError.integrity }
        let index = try JSONDecoder().decode(Index.self, from: data)
        guard index.format == "paeonia-data-export", index.formatVersion == 3,
              index.userID == export.userID, index.exportID == export.id, index.zipFiles == parts,
              index.includesFiles == export.includesFiles else { throw DataExportServiceError.integrity }
        var expectedRows = export.rowCount
        for table in index.files {
            try table.validate()
            guard table.entries <= expectedRows else { throw DataExportServiceError.integrity }
            expectedRows -= table.entries
            guard pending.updateValue(table, forKey: table.path) == nil else {
                throw DataExportServiceError.integrity
            }
        }
        guard expectedRows == 0 else { throw DataExportServiceError.integrity }
        indexData = data
    }

    mutating func accept(_ path: String, zip: String, count: Int) throws -> String {
        guard let table = pending.removeValue(forKey: path), table.zipFile == zip, table.entries == count else {
            throw DataExportServiceError.integrity
        }
        return table.table
    }

    /// Write the actual number of files opened here. The service cannot know which historical
    /// keys are available on this device, or how many items had to be omitted.
    func finish(included: Int) throws -> Data {
        guard hasReadme, pending.isEmpty, let indexData,
              var index = try JSONSerialization.jsonObject(with: indexData) as? [String: Any],
              let media = index["media_files"] as? [String: Int],
              media["included"] == export.fileCount, media["left_out"] == export.skippedFileCount,
              included >= 0, included <= export.fileCount else { throw DataExportServiceError.integrity }
        index["media_files"] = [
            "included": included, "left_out": export.skippedFileCount + (export.fileCount - included)
        ]
        return try JSONSerialization.data(withJSONObject: index, options: [.prettyPrinted, .sortedKeys])
    }
}
