import Foundation

/// Where a "Download my data" copy is. A copy is built on the server, so it
/// spends a while `preparing` before the person can download it.
nonisolated enum DataExportStatus: String, Decodable, Equatable, Sendable {
    case preparing
    case ready
    case failed
    case expired
}

/// The person's newest copy of their data, as the server reports it.
nonisolated struct DataExport: Equatable, Identifiable, Sendable {
    let id: UUID
    let userID: UUID
    let deviceAssembly: Bool
    let status: DataExportStatus
    /// 0 to 1 while the copy is being built.
    let progress: Double
    let includesFiles: Bool
    let readyAt: Date?
    /// When the server deletes the files of a ready copy.
    let expiresAt: Date?
    /// How many zip files the copy has. A lot of photos make several.
    let partCount: Int
    let byteSize: Int64
    let rowCount: Int
    let fileCount: Int
    /// Photos, voice messages and drawings that could not be included.
    let skippedFileCount: Int
    /// A closed account can use an approved installation solely to read this copy.
    var ownerArchiveID: UUID?

    func isReady(at date: Date = .now) -> Bool {
        deviceAssembly && status == .ready && (expiresAt ?? .distantPast) > date
    }
}

nonisolated struct RemoteDataExport: Decodable, Equatable, Sendable {
    let id: UUID
    let userID: UUID
    let deviceAssembly: Bool
    let status: DataExportStatus
    let progress: Double
    let includeFiles: Bool
    let readyAt: Date?
    let expiresAt: Date?
    let partCount: Int
    let byteSize: Int64
    let rowCount: Int
    let fileCount: Int
    let skippedFileCount: Int
    let ownerArchiveID: UUID?

    var export: DataExport {
        DataExport(
            id: id,
            userID: userID,
            deviceAssembly: deviceAssembly,
            status: !deviceAssembly && (status == .ready || status == .preparing) ? .expired : status,
            progress: progress,
            includesFiles: includeFiles,
            readyAt: readyAt,
            expiresAt: expiresAt,
            partCount: partCount,
            byteSize: byteSize,
            rowCount: rowCount,
            fileCount: fileCount,
            skippedFileCount: skippedFileCount,
            ownerArchiveID: ownerArchiveID
        )
    }

    enum CodingKeys: String, CodingKey {
        case id
        case userID = "user_id"
        case deviceAssembly = "device_assembly"
        case status
        case progress
        case includeFiles = "include_files"
        case readyAt = "ready_at"
        case expiresAt = "expires_at"
        case partCount = "part_count"
        case byteSize = "byte_size"
        case rowCount = "row_count"
        case fileCount = "file_count"
        case skippedFileCount = "skipped_file_count"
        case ownerArchiveID = "owner_archive_id"
    }
}

/// A signed link to one part of the encrypted transfer. The phone sends its random proof separately.
nonisolated struct DataExportDownloadLink: Decodable, Equatable, Sendable {
    let exportID: UUID
    let userID: UUID
    let scopeHash: String
    let sha256: String
    let partNumber: Int
    let fileName: String
    let byteSize: Int64
    let url: URL
    let expiresAt: Date

    func samePart(as other: Self) -> Bool {
        exportID == other.exportID && userID == other.userID && scopeHash == other.scopeHash &&
            sha256 == other.sha256 && fileName == other.fileName && partNumber == other.partNumber &&
            byteSize == other.byteSize
    }

    enum CodingKeys: String, CodingKey {
        case exportID = "export_id"
        case userID = "user_id"
        case scopeHash = "scope_hash"
        case sha256
        case partNumber = "part_number"
        case fileName = "file_name"
        case byteSize = "byte_size"
        case url
        case expiresAt = "expires_at"
    }
}

/// How far a download of all the zip files has come.
nonisolated struct DataExportDownloadProgress: Equatable, Sendable {
    /// The zip file being downloaded, counted from 1.
    let part: Int
    let partCount: Int
    /// 0 to 1 across all zip files.
    let fraction: Double
}

nonisolated enum DataExportServiceError: Error, Equatable {
    /// The server refused the request: three copies a day is the limit.
    case limitReached
    /// The copy is gone, or it is not this person's.
    case notAvailable
    case integrity
    case diskFull
}
