import CryptoKit
import Foundation
import zlib

/// The server sends a four-byte big-endian index length, a UTF-8 index and the entries in order.
/// Verify the digest from the authenticated response before parsing anything from storage.
nonisolated struct DataExportPart {
    static let maximumBytes = 128 * 1_024 * 1_024
    private static let maximumEntry = 20 * 1_024 * 1_024

    struct Entry: Decodable {
        let path: String
        let bytes: Int
        let size: Int
        let kind: Kind

        enum Kind: String, Decodable {
            case rows
            case index
            case media
        }

        func read(from file: FileHandle) throws -> Data {
            guard kind != .media else { throw DataExportServiceError.integrity }
            let data = try file.exportBytes(count: bytes)
            if kind == .rows { return try DataExportPart.inflate(data, size: size) }
            return data
        }

        fileprivate func validate() throws {
            try DataExportZIP.validate(path)
            guard (1...maximumBytes).contains(bytes), (1...maximumBytes).contains(size) else {
                throw DataExportServiceError.integrity
            }
            switch kind {
            case .rows:
                guard path.hasSuffix(".json"), size <= maximumEntry, bytes <= maximumEntry else {
                    throw DataExportServiceError.integrity
                }
            case .index:
                guard size == bytes, size <= maximumEntry, path == "README.md" || path == "manifest.json" else {
                    throw DataExportServiceError.integrity
                }
            case .media:
                guard bytes == size, path.hasPrefix("files/") else { throw DataExportServiceError.integrity }
            }
        }
    }

    private struct Header: Decodable {
        let version: Int
        let exportID: UUID
        let userID: UUID
        let scopeHash: String
        let partNumber: Int
        let partCount: Int
        let entries: [Entry]

        enum CodingKeys: String, CodingKey {
            case version
            case exportID = "export_id"
            case userID = "user_id"
            case scopeHash = "scope_hash"
            case partNumber = "part_number"
            case partCount = "part_count"
            case entries
        }
    }

    static func read(
        _ url: URL, link: DataExportDownloadLink, partCount: Int,
        consume: (Entry, FileHandle) throws -> Void
    ) throws {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        try verify(file, link: link)
        let length = try file.exportBytes(count: 4).reduce(0) { ($0 << 8) | Int($1) }
        guard length <= 1_048_576 else { throw DataExportServiceError.integrity }
        let data = try file.exportBytes(count: length)
        let header = try JSONDecoder().decode(Header.self, from: data)
        guard header.version == 3, header.exportID == link.exportID, header.userID == link.userID,
              header.scopeHash == link.scopeHash, header.partNumber == link.partNumber, header.partCount == partCount,
              header.entries.count <= 3_002 else {
            throw DataExportServiceError.integrity
        }
        var position = length + 4
        var expanded = 0
        for entry in header.entries {
            try Task.checkCancellation()
            try entry.validate()
            position += entry.bytes
            expanded += entry.size
            guard position <= link.byteSize, expanded <= maximumBytes else { throw DataExportServiceError.integrity }
            try consume(entry, file)
            guard try file.offset() == position else { throw DataExportServiceError.integrity }
        }
        guard position == link.byteSize else { throw DataExportServiceError.integrity }
    }

    private static func verify(_ file: FileHandle, link: DataExportDownloadLink) throws {
        guard link.byteSize > 4, link.byteSize <= maximumBytes, try file.seekToEnd() == link.byteSize else {
            throw DataExportServiceError.integrity
        }
        try file.seek(toOffset: 0)
        var digest = SHA256()
        try file.readExport(count: Int(link.byteSize)) { digest.update(data: $0) }
        guard digest.finalize().paeoniaHexString == link.sha256 else { throw DataExportServiceError.integrity }
        try file.seek(toOffset: 0)
    }

    /// The exact decompressed length and maximum are checked before allocating. Do not accept
    /// a valid compressed prefix with an unaccounted suffix or a truncated end marker.
    private static func inflate(_ bytes: Data, size: Int) throws -> Data {
        var stream = z_stream()
        let result = inflateInit2_(&stream, -MAX_WBITS, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size))
        guard result == Z_OK else { throw DataExportServiceError.integrity }
        defer { inflateEnd(&stream) }
        var output = Data(count: size)
        let status = bytes.withUnsafeBytes { input in
            output.withUnsafeMutableBytes { buffer in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: UInt8.self).baseAddress)
                stream.avail_in = uInt(input.count)
                stream.next_out = buffer.bindMemory(to: UInt8.self).baseAddress
                stream.avail_out = uInt(buffer.count)
                return zlib.inflate(&stream, Z_FINISH)
            }
        }
        guard status == Z_STREAM_END, stream.total_in == bytes.count, stream.total_out == size else {
            throw DataExportServiceError.integrity
        }
        return output
    }
}
