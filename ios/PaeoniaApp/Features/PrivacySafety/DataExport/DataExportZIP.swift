import Foundation
import zlib

/// Writes one bounded ZIP32 part. Each entry is stored without recompression, so a video
/// streams one authenticated segment at a time without a second plaintext file.
nonisolated final class DataExportZIP {
    private struct Record {
        let path: Data
        let offset: UInt32
        let length: UInt32
        let crc: UInt32

        func header(central: Bool) -> Data {
            var data = Data()
            data.little(UInt32(central ? 0x0201_4b50 : 0x0403_4b50))
            if central { data.little(UInt16(20)) }
            data.little(UInt16(20))
            data.little(UInt16(0x0800)) // UTF-8
            data.little(UInt16(0))
            data.little(UInt16(0))
            data.little(UInt16(0x0021)) // January 1, 1980, the first legal ZIP date
            data.little(crc)
            data.little(length)
            data.little(length)
            data.little(UInt16(path.count))
            data.little(UInt16(0))
            if central {
                data.append(Data(count: 10))
                data.little(offset)
            }
            data.append(path)
            return data
        }
    }

    private let url: URL
    private var output: FileHandle
    private var records = [Record]()
    private var paths = Set<String>()

    init(url: URL) throws {
        self.url = url
        output = try DataExportWorkspace.newFile(url)
    }

    /// A media index may refer to files in much later parts. Keep its directory records
    /// without holding a file descriptor open for each part that still needs an index.
    func resumeLater() throws -> () throws -> DataExportZIP {
        let end = try output.offset()
        try output.close()
        return {
            self.output = try FileHandle(forWritingTo: self.url)
            guard try self.output.seekToEnd() == end else { throw DataExportServiceError.integrity }
            return self
        }
    }

    func add(_ data: Data, path: String) throws {
        let offset = try start(path)
        guard let length = UInt32(exactly: data.count) else { throw DataExportServiceError.integrity }
        let record = Record(path: Data(path.utf8), offset: offset, length: length, crc: data.exportCRC())
        try output.write(contentsOf: record.header(central: false))
        try output.write(contentsOf: data)
        records.append(record)
    }

    /// Patch the local header only after the complete entry has authenticated. The ZIP is
    /// unpublished until every part succeeds. Failure removes any provisional plaintext.
    func add(path: String, stream: (_ write: (Data) throws -> Void) throws -> Void) throws {
        let offset = try start(path)
        let name = Data(path.utf8)
        do {
            let placeholder = Record(path: name, offset: offset, length: 0, crc: 0)
            try output.write(contentsOf: placeholder.header(central: false))
            var length = 0
            var crc: UInt32 = 0
            try stream { chunk in
                try Task.checkCancellation()
                guard chunk.count <= DataExportPart.maximumBytes - length else {
                    throw DataExportServiceError.integrity
                }
                length += chunk.count
                crc = chunk.exportCRC(seed: crc)
                try output.write(contentsOf: chunk)
            }
            try Task.checkCancellation()
            guard length > 0 else { throw DataExportServiceError.integrity }
            let record = Record(path: name, offset: offset, length: UInt32(length), crc: crc)
            let end = try output.offset()
            try output.seek(toOffset: UInt64(offset))
            try output.write(contentsOf: record.header(central: false))
            try output.seek(toOffset: end)
            records.append(record)
        } catch {
            try output.truncate(atOffset: UInt64(offset))
            try output.seek(toOffset: UInt64(offset))
            throw error
        }
    }

    private func start(_ path: String) throws -> UInt32 {
        try Task.checkCancellation()
        try Self.validate(path)
        guard paths.insert(path.lowercased()).inserted, records.count < 65_535,
              let offset = try UInt32(exactly: output.offset()) else {
            throw DataExportServiceError.integrity
        }
        return offset
    }

    /// No generated path may point outside the destination on extraction, including on Windows.
    static func validate(_ path: String) throws {
        let names = path.split(separator: "/", omittingEmptySubsequences: false)
        guard (1...240).contains(path.utf8.count), names.count <= 3 else { throw DataExportServiceError.integrity }
        for name in names {
            guard !name.isEmpty, !name.hasPrefix("."), !name.hasSuffix("."),
                  name.utf8.allSatisfy(validByte) else { throw DataExportServiceError.integrity }
        }
    }

    private static func validByte(_ byte: UInt8) -> Bool {
        switch byte {
        case 45, 46, 48...57, 65...90, 95, 97...122: true
        default: false
        }
    }

    func finish() throws {
        try Task.checkCancellation()
        guard let start = try UInt32(exactly: output.offset()) else { throw DataExportServiceError.integrity }
        for record in records {
            try output.write(contentsOf: record.header(central: true))
        }
        guard let end = try UInt32(exactly: output.offset()) else { throw DataExportServiceError.integrity }
        var footer = Data()
        footer.little(UInt32(0x0605_4b50))
        footer.little(UInt32(0))
        footer.little(UInt16(records.count))
        footer.little(UInt16(records.count))
        footer.little(end - start)
        footer.little(start)
        footer.little(UInt16(0))
        try output.write(contentsOf: footer)
        try output.close()
    }

    deinit { try? output.close() }
}

private nonisolated extension Data {
    mutating func little<T: FixedWidthInteger>(_ value: T) {
        Swift.withUnsafeBytes(of: value.littleEndian) { append(contentsOf: $0) }
    }

    func exportCRC(seed: UInt32 = 0) -> UInt32 {
        withUnsafeBytes { bytes in
            UInt32(crc32(uLong(seed), bytes.bindMemory(to: UInt8.self).baseAddress, uInt(bytes.count)))
        }
    }
}
