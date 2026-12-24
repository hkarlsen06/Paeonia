import CryptoKit
import Foundation
#if canImport(Security)
import Security
#endif

/// Tink AES256_GCM_HKDF_1MB, RAW, HKDF-SHA256.
/// https://developers.google.com/tink/streaming-aead/aes_gcm_hkdf_streaming
///
/// Use a random file key per asset. The authenticated descriptor supplies the plaintext
/// length and context (including the asset identity, version and length) independently of storage.
package nonisolated enum EncryptedMediaStream {
    package enum Failure: Error, Equatable {
        case invalidLength, invalidRange, invalidHeader, invalidKey, emptyContext, randomnessUnavailable
    }

    package static let headerRange = 0..<40
    private static let segmentSize = 1_048_576
    private static let tagSize = 16
    private static let capacity = segmentSize - tagSize

    package static func ciphertextLength(for plaintextLength: Int) throws -> Int {
        try Layout(plaintextLength).ciphertextLength
    }

    package static func seal(_ data: Data, key: SymmetricKey, context: Data) throws -> Data {
        try Task.checkCancellation()
        let layout = try Layout(data.count)
        var result = Data(capacity: layout.ciphertextLength)
        try layout.seal(data, key: key, context: context) { result.append($0) }
        try Task.checkCancellation()
        return result
    }

    package static func open(_ data: Data, key: SymmetricKey, context: Data, plaintextLength: Int) throws -> Data {
        let reader = try Reader(
            header: data.prefix(headerRange.count), key: key, context: context,
            plaintextLength: plaintextLength, ciphertextLength: data.count
        )
        return try reader.open(data.dropFirst(headerRange.count), for: 0..<plaintextLength)
    }

    /// Fetch the header once and check total size against Content-Range on every request.
    /// Only the fetched segments are authenticated. A successful range read says nothing
    /// about the availability or integrity of segments outside that range.
    struct Reader: Sendable {
        fileprivate let layout: Layout
        private let cipher: Cipher

        init(
            header: Data, key: SymmetricKey, context: Data, plaintextLength: Int, ciphertextLength: Int
        ) throws {
            layout = try Layout(plaintextLength)
            guard layout.ciphertextLength == ciphertextLength else { throw Failure.invalidLength }
            cipher = try Cipher(header: header, key: key, context: context)
        }

        /// The exact contiguous ciphertext bytes to fetch, excluding the 40-byte header.
        func ciphertextRange(for requested: Range<Int>) throws -> Range<Int> {
            let indices = try layout.covering(requested)
            let start = layout.sealedRange(indices.lowerBound).lowerBound
            return start..<layout.sealedRange(indices.upperBound).upperBound
        }

        func open(_ ciphertext: Data, for requested: Range<Int>) throws -> Data {
            try Task.checkCancellation()
            let span = try ciphertextRange(for: requested)
            guard span.count == ciphertext.count else { throw Failure.invalidLength }
            return try open(requested) { sealed in
                let start = ciphertext.startIndex + (sealed.lowerBound - span.lowerBound)
                return ciphertext[start..<(start + sealed.count)]
            }
        }

        fileprivate func open(_ requested: Range<Int>, read: (Range<Int>) throws -> Data) throws -> Data {
            let indices = try layout.covering(requested)
            var result = Data(capacity: min(requested.count, segmentSize))
            for index in indices {
                try Task.checkCancellation()
                try autoreleasepool {
                    let segment = try openSegment(read(layout.sealedRange(index)), at: index)
                    let plain = layout.plainRange(index)
                    let wanted = requested.clamped(to: plain)
                    let offset = segment.startIndex + (wanted.lowerBound - plain.lowerBound)
                    result.append(segment[offset..<(offset + wanted.count)])
                }
            }
            try Task.checkCancellation()
            return result
        }

        fileprivate func openSegment(_ bytes: Data, at index: Int) throws -> Data {
            guard bytes.count == layout.sealedRange(index).count else { throw Failure.invalidLength }
            let box = try AES.GCM.SealedBox(
                nonce: cipher.nonce(at: index, last: index == layout.last),
                ciphertext: bytes.dropLast(tagSize),
                tag: bytes.suffix(tagSize)
            )
            return try AES.GCM.open(box, using: cipher.key)
        }
    }

    /// The first segment includes the header. Even an empty file has a final authentication tag.
    fileprivate struct Layout: Sendable {
        let plaintextLength: Int
        let ciphertextLength: Int
        let last: Int

        init(_ length: Int) throws {
            let maximum = (Int(UInt32.max) + 1) * capacity - headerRange.count
            guard (0...maximum).contains(length) else { throw Failure.invalidLength }
            plaintextLength = length
            last = (length + headerRange.count - 1) / capacity
            ciphertextLength = length + headerRange.count + (last + 1) * tagSize
        }

        func covering(_ range: Range<Int>) throws -> ClosedRange<Int> {
            guard range.lowerBound >= 0, range.upperBound <= plaintextLength else { throw Failure.invalidRange }
            if plaintextLength == 0 { return 0...0 }
            guard !range.isEmpty else { throw Failure.invalidRange }
            let firstIndex = (range.lowerBound + headerRange.count) / capacity
            let lastIndex = (range.upperBound + headerRange.count - 1) / capacity
            return firstIndex...lastIndex
        }

        func plainRange(_ index: Int) -> Range<Int> {
            let start = max(0, index * capacity - headerRange.count)
            return start..<min(plaintextLength, (index + 1) * capacity - headerRange.count)
        }

        func sealedRange(_ index: Int) -> Range<Int> {
            let start = max(headerRange.count, index * segmentSize)
            return start..<min(ciphertextLength, (index + 1) * segmentSize)
        }

        func seal(_ data: Data, key: SymmetricKey, context: Data, write: (Data) throws -> Void) throws {
            try seal(key: key, context: context, read: { range in
                data[(data.startIndex + range.lowerBound)..<(data.startIndex + range.upperBound)]
            }, write: write)
        }

        func seal(
            key: SymmetricKey, context: Data,
            read: (Range<Int>) throws -> Data, write: (Data) throws -> Void
        ) throws {
            var header = [UInt8](repeating: 0, count: headerRange.count)
            #if canImport(Security)
            guard SecRandomCopyBytes(kSecRandomDefault, header.count, &header) == errSecSuccess else {
                throw Failure.randomnessUnavailable
            }
            #else
            var random = SystemRandomNumberGenerator()
            for index in header.indices { header[index] = UInt8.random(in: .min ... .max, using: &random) }
            #endif
            header[0] = UInt8(headerRange.count)
            let cipher = try Cipher(header: Data(header), key: key, context: context)
            try write(Data(header))
            for index in 0...last {
                try Task.checkCancellation()
                try autoreleasepool {
                    let bytes = try read(plainRange(index))
                    guard bytes.count == plainRange(index).count else { throw Failure.invalidLength }
                    let nonce = try cipher.nonce(at: index, last: index == last)
                    let box = try AES.GCM.seal(bytes, using: cipher.key, nonce: nonce)
                    try write(box.ciphertext)
                    try write(box.tag)
                }
            }
        }
    }

    private struct Cipher: Sendable {
        let key: SymmetricKey
        let noncePrefix: [UInt8]

        init(header: Data, key: SymmetricKey, context: Data) throws {
            guard key.bitCount == 256 else { throw Failure.invalidKey }
            guard !context.isEmpty else { throw Failure.emptyContext }
            guard header.count == headerRange.count, header.first == UInt8(headerRange.count) else {
                throw Failure.invalidHeader
            }
            let salt = header.dropFirst().prefix(32)
            self.key = HKDF<SHA256>.deriveKey(
                inputKeyMaterial: key, salt: salt, info: context, outputByteCount: 32
            )
            noncePrefix = Array(header.suffix(7))
        }

        func nonce(at index: Int, last: Bool) throws -> AES.GCM.Nonce {
            var bytes = noncePrefix
            withUnsafeBytes(of: UInt32(index).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(last ? 1 : 0)
            return try AES.GCM.Nonce(data: bytes)
        }
    }
}

nonisolated extension EncryptedMediaStream {
    /// Stage a retryable upload without allocating a second file-sized buffer.
    @discardableResult
    package static func seal(
        _ data: Data, to destination: URL, key: SymmetricKey, context: Data
    ) throws -> SHA256.Digest {
        let layout = try Layout(data.count)
        var digest = SHA256()
        try writeFile(to: destination, protection: .completeFileProtectionUntilFirstUserAuthentication) { output in
            try layout.seal(data, key: key, context: context) { bytes in
                digest.update(data: bytes)
                try output.write(contentsOf: bytes)
            }
        }
        return digest.finalize()
    }

    package static func sealFile(
        _ source: URL, to destination: URL, key: SymmetricKey, context: Data, plaintextLength: Int
    ) throws {
        let layout = try Layout(plaintextLength)
        try transform(
            source, length: plaintextLength, to: destination,
            protection: .completeFileProtectionUntilFirstUserAuthentication
        ) { input, output in
            try layout.seal(key: key, context: context, read: { range in
                try readExactly(range.count, from: input)
            }, write: { try output.write(contentsOf: $0) })
        }
    }

    /// For seeking in a cached encrypted video, without a plaintext copy of the full file.
    package static func openFile(
        _ source: URL, range: Range<Int>, key: SymmetricKey, context: Data, plaintextLength: Int
    ) throws -> Data {
        try Task.checkCancellation()
        return try autoreleasepool {
            let input = try FileHandle(forReadingFrom: source)
            defer { try? input.close() }
            guard let length = try Int(exactly: input.seekToEnd()) else { throw Failure.invalidLength }
            try input.seek(toOffset: 0)
            let reader = try Reader(
                header: readExactly(headerRange.count, from: input), key: key, context: context,
                plaintextLength: plaintextLength, ciphertextLength: length
            )
            let start = try reader.ciphertextRange(for: range).lowerBound
            try input.seek(toOffset: UInt64(start))
            return try reader.open(range) { try readExactly($0.count, from: input) }
        }
    }

    @discardableResult
    package static func openFile(
        _ source: URL, to destination: URL, key: SymmetricKey, context: Data, plaintextLength: Int
    ) throws -> SHA256.Digest {
        let length = try ciphertextLength(for: plaintextLength)
        var digest: SHA256.Digest?
        try transform(source, length: length, to: destination, protection: .completeFileProtection) { input, output in
            digest = try openEntry(
                Entry(input: input, byteCount: length), key: key, context: context, plaintextLength: plaintextLength
            ) { try output.write(contentsOf: $0) }
        }
        guard let digest else { throw Failure.invalidLength }
        return digest
    }

    /// A single bounded ciphertext inside a container, starting at the current file position.
    package struct Entry {
        package let input: FileHandle
        package let byteCount: Int

        package init(input: FileHandle, byteCount: Int) {
            self.input = input
            self.byteCount = byteCount
        }
    }

    /// Read one entry of a larger authenticated container, leaving the input at the next entry.
    /// The caller discards its provisional output unless the complete digest also matches.
    static func openEntry(
        _ entry: Entry, key: SymmetricKey, context: Data, plaintextLength: Int,
        write: (Data) throws -> Void
    ) throws -> SHA256.Digest {
        try Task.checkCancellation()
        guard try self.ciphertextLength(for: plaintextLength) == entry.byteCount else {
            throw Failure.invalidLength
        }
        let header = try readExactly(headerRange.count, from: entry.input)
        let reader = try Reader(
            header: header, key: key, context: context,
            plaintextLength: plaintextLength, ciphertextLength: entry.byteCount
        )
        var digest = SHA256()
        digest.update(data: header)
        for index in 0...reader.layout.last {
            try Task.checkCancellation()
            try autoreleasepool {
                let sealed = try readExactly(reader.layout.sealedRange(index).count, from: entry.input)
                digest.update(data: sealed)
                let plain = try reader.openSegment(sealed, at: index)
                try Task.checkCancellation()
                try write(plain)
            }
        }
        try Task.checkCancellation()
        return digest.finalize()
    }

    static func readExactly(_ count: Int, from input: FileHandle) throws -> Data {
        var bytes = Data()
        while bytes.count < count {
            guard let part = try input.read(upToCount: count - bytes.count), !part.isEmpty else {
                throw Failure.invalidLength
            }
            if part.count == count { return part }
            bytes.append(part)
        }
        return bytes
    }

    private static func transform(
        _ source: URL, length: Int, to destination: URL, protection: Data.WritingOptions,
        _ operation: (FileHandle, FileHandle) throws -> Void
    ) throws {
        try Task.checkCancellation()
        let input = try FileHandle(forReadingFrom: source)
        defer { try? input.close() }
        guard try input.seekToEnd() == UInt64(length) else { throw Failure.invalidLength }
        try input.seek(toOffset: 0)
        try writeFile(to: destination, protection: protection) { output in
            try operation(input, output)
            guard try input.seekToEnd() == UInt64(length) else { throw Failure.invalidLength }
        }
    }

    /// Publish a complete result, leaving existing destinations and pending uploads untouched.
    private static func writeFile(
        to destination: URL, protection: Data.WritingOptions, _ write: (FileHandle) throws -> Void
    ) throws {
        try Task.checkCancellation()
        var partial = destination.deletingLastPathComponent().appendingPathComponent(".\(UUID().uuidString).partial")
        #if os(macOS)
        // macOS may refuse an iOS protection class. The host harness uses
        // owner-only files. No bytes are written before permissions are set.
        try Data().write(to: partial, options: .withoutOverwriting)
        #else
        try Data().write(to: partial, options: [.withoutOverwriting, protection])
        #endif
        defer { try? FileManager.default.removeItem(at: partial) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: partial.path)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try partial.setResourceValues(values)
        let output = try FileHandle(forWritingTo: partial)
        do {
            try write(output)
            try output.close()
        } catch {
            try? output.close()
            throw error
        }
        try Task.checkCancellation()
        try FileManager.default.moveItem(at: partial, to: destination)
    }
}
