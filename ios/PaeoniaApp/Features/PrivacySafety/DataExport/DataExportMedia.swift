import CryptoKit
import Foundation

/// The metadata chunks precede the file bytes, possibly by many parts. Keep only the signed
/// references on disk between parts. Never serialize an opened descriptor or a file key.
nonisolated final class DataExportMedia {
    private struct Item: Codable {
        let source: String
        let destination: String?
        let reference: EncryptedMediaReference?
        let disclosedSHA: String?
    }

    private let workspace: DataExportWorkspace
    private let export: DataExport
    private let encryption: PaeoniaEncryption
    private var pending = 0
    private var received = 0
    private var included = 0
    private var failedFiles = Set<String>()

    init(workspace: DataExportWorkspace, export: DataExport, encryption: PaeoniaEncryption) {
        self.workspace = workspace
        self.export = export
        self.encryption = encryption
    }

    /// Validate the reference even when the requester chose to leave out the files.
    func register(row: inout [String: Any], missing: DataExportRows.Missing) throws {
        guard let owner = row["owner_user_id"] as? String, UUID(uuidString: owner) == export.userID,
              row["reservation_epoch_id"] == nil, row["reservation_previous_epoch_id"] == nil,
              row["reservation_device_id"] == nil,
              row["shared_encrypted_descriptor"] == nil, row["bucket"] as? String != "report-snapshots" else {
            throw DataExportServiceError.integrity
        }
        defer {
            row["reserved_by_client_operation_id"] = nil
            row["encrypted_descriptor"] = nil
            row["storage_path"] = nil
        }
        let source = row["file"] as? String
        if source != nil || row["encrypted_descriptor"] != nil {
            try requireAvailable(row)
        }
        if let source {
            guard export.includesFiles, let id = row["id"] as? String, Self.id(source) == UUID(uuidString: id) else {
                throw DataExportServiceError.integrity
            }
        }
        if row["encrypted_descriptor"] == nil {
            if let source { try registerDisclosure(row, source: source) }
            return
        }
        let reference = try reference(from: row)
        row["stored_bytes"] = row.removeValue(forKey: "byte_size")
        row["sha256"] = nil
        let metadata = try verifiedMetadata(reference, row: row, missing: missing)
        row["mime_type"] = metadata?.mimeType
        row["width"] = metadata?.width
        row["height"] = metadata?.height
        row["duration_ms"] = metadata?.durationMs
        if let source {
            let destination = metadata.map { (source as NSString).deletingPathExtension + "." + $0.fileExtension }
            row["file"] = destination.map { $0 as Any } ?? NSNull()
            try remember(Item(source: source, destination: destination, reference: reference, disclosedSHA: nil))
        }
    }

    private func reference(from row: [String: Any]) throws -> EncryptedMediaReference {
        func id(_ field: String) throws -> UUID {
            guard let value = row[field] as? String, let identifier = UUID(uuidString: value) else {
                throw DataExportServiceError.integrity
            }
            return identifier
        }
        guard let purpose = row["upload_purpose"] as? String, let type = row["media_type"] as? String,
              let count = row["byte_size"] as? Int, let digest = row["sha256"] as? String,
              let descriptor = row["encrypted_descriptor"] as? String else { throw DataExportServiceError.integrity }
        let item = try MediaFileIdentity(
            id: id("id"), ownerUserID: export.userID, parentID: id("reserved_parent_id"),
            reserveOperationID: id("reserved_by_client_operation_id"), purpose: purpose, mediaType: type
        )
        return EncryptedMediaReference(item: item, byteSize: count, sha256: digest, encryptedDescriptor: descriptor)
    }

    private func requireAvailable(_ row: [String: Any]) throws {
        guard row["upload_status"] as? String == "finalized", row["deleted_at"] == nil,
              row["storage_delete_status"] as? String == "none",
              row["moderation_status"] as? String != "removed", row["moderation_status"] as? String != "rejected" else {
            throw DataExportServiceError.integrity
        }
    }

    private func verifiedMetadata(
        _ reference: EncryptedMediaReference, row: [String: Any], missing: DataExportRows.Missing
    ) throws -> EncryptedMediaMetadata? {
        try reference.validate()
        let header = try encryption.inspect(reference.encryptedDescriptor)
        let couple = (row["couple_id"] as? String).flatMap(UUID.init(uuidString:))
        guard header.binding.kind == "media_" + reference.item.purpose,
              header.couple == nil || header.couple == couple else {
            throw DataExportServiceError.integrity
        }
        return try DataExportGap.open("file_metadata", missing: missing) {
            try EncryptedMedia.metadataForExport(reference: reference, requester: export.userID, encryption: encryption)
        }
    }

    private func registerDisclosure(_ row: [String: Any], source: String) throws {
        guard row["upload_purpose"] as? String == "problem_report_screenshot",
              row["reserved_parent_kind"] as? String == "problem_report",
              source.hasPrefix("files/problem-report-screenshots/"),
              let sha = row["sha256"] as? String else { throw DataExportServiceError.integrity }
        try remember(Item(source: source, destination: source, reference: nil, disclosedSHA: sha))
    }

    private static func id(_ path: String) -> UUID? {
        let name = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard name.wholeMatch(of: /[0-9]{4}-[0-9]{2}-[0-9]{2}_[a-f0-9-]{36}/) != nil else { return nil }
        return UUID(uuidString: String(name.suffix(36)))
    }

    private func index(_ path: String) throws -> URL {
        try DataExportZIP.validate(path)
        guard let id = Self.id(path) else { throw DataExportServiceError.integrity }
        return workspace.staging.appending(path: id.uuidString + ".reference")
    }

    private func remember(_ item: Item) throws {
        let url = try index(item.source)
        let data = try JSONEncoder().encode(item)
        try data.write(to: url, options: DataExportWorkspace.writeOptions)
        pending += 1
    }

    func include(_ entry: DataExportPart.Entry, from input: FileHandle, in zip: DataExportZIP) throws {
        let stored = try index(entry.path)
        let item = try JSONDecoder().decode(Item.self, from: Data(contentsOf: stored))
        guard item.source == entry.path else { throw DataExportServiceError.integrity }
        try FileManager.default.removeItem(at: stored)
        pending -= 1
        received += 1
        guard let destination = item.destination else {
            // Even if this phone has lost the decryption key, the transport must still
            // match the ciphertext length and digest stored in its media row.
            guard let reference = item.reference, reference.byteSize == entry.bytes else {
                throw DataExportServiceError.integrity
            }
            try verify(input, count: entry.bytes, expected: reference.sha256) { _ in }
            return
        }
        if let reference = item.reference {
            guard reference.byteSize == entry.bytes else { throw DataExportServiceError.integrity }
            let start = try input.offset()
            do {
                try zip.add(path: destination) { write in
                    try EncryptedMedia.openForExport(
                        .init(input: input, byteCount: entry.bytes), reference: reference,
                        requester: export.userID, encryption: encryption, write: write
                    )
                }
            } catch CryptoKitError.authenticationFailure, EncryptedMediaStream.Failure.invalidHeader,
                    ContentProtectionError.malformed {
                // A failed segment can leave unread bytes. The ZIP has rolled back the whole
                // entry. Check the complete ciphertext against its signed digest before skipping it.
                try input.seek(toOffset: start)
                try verify(input, count: entry.bytes, expected: reference.sha256) { _ in }
                failedFiles.insert(destination)
                return
            }
        } else {
            guard let sha = item.disclosedSHA else { throw DataExportServiceError.integrity }
            try zip.add(path: destination) { write in
                try verify(input, count: entry.bytes, expected: sha, write: write)
            }
        }
        included += 1
    }

    var hasFailedFiles: Bool { !failedFiles.isEmpty }

    func removeFailedFile(_ row: inout DataExportRows.Row) -> Bool {
        guard let file = row["file"] as? String, failedFiles.remove(file) != nil else { return false }
        row["file"] = NSNull()
        return true
    }

    private func verify(
        _ input: FileHandle, count: Int, expected: String, write: (Data) throws -> Void
    ) throws {
        var digest = SHA256()
        try input.readExport(count: count) { bytes in
            digest.update(data: bytes)
            try write(bytes)
        }
        guard digest.finalize().paeoniaHexString == expected else { throw DataExportServiceError.integrity }
    }

    func finish() throws -> Int {
        guard pending == 0, received == export.fileCount, failedFiles.isEmpty else {
            throw DataExportServiceError.integrity
        }
        return included
    }
}
