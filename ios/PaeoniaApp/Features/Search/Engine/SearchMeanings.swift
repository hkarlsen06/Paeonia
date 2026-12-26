import Foundation

/// What words mean, as a table of short vectors that ships with the app: words with nearby meanings
/// have nearby vectors, in English and Norwegian together, so "apartment" is close to "leilighet".
/// `scripts/search-words` builds the file. Nothing is looked up anywhere but in it.
///
/// The file is `PSW2`, the number of words and of values per word as little-endian `UInt32`, the
/// sorted 32-bit hash of each word's stem, one byte per word for how telling it is, and the vectors
/// as two 4-bit values from -7 to 7 per byte, the first in the low half, each with 8 added. A word
/// that means something else than the others with its stem, as "sommer" does next to "som", has a row
/// of its own under "=" and the word as it is spelled. "Flat" means two things, so its other meaning
/// has a row under "2" and the same key, and a third under "3".
package final class SearchMeanings: Sendable {
    package let dimensions: Int
    private let count: Int
    private let data: Data
    private let hashesAt = 12
    private let weightsAt: Int
    private let vectorsAt: Int

    package init?(data: Data) {
        guard data.count > hashesAt, data.prefix(4) == Data("PSW2".utf8) else { return nil }
        (count, dimensions) = data.withUnsafeBytes { bytes in
            (Int(Self.number(at: 4, in: bytes)), Int(Self.number(at: 8, in: bytes)))
        }
        weightsAt = hashesAt + count * 4
        vectorsAt = weightsAt + count
        guard data.count == vectorsAt + count * dimensions / 2, dimensions.isMultiple(of: 2) else { return nil }
        self.data = data
    }

    package convenience init?(url: URL) {
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return nil }
        self.init(data: data)
    }

    struct Entry {
        /// Unit length.
        let vector: [Float]
        /// What else the word means, when it means more than one thing.
        var others: [[Float]] = []
        /// From 0 for a word that is everywhere, such as "the", to 1 for a rare one.
        let weight: Float
    }

    /// The word's own meaning, or for a compound the table lacks, its two parts' together.
    func meaning(of spelling: String) -> Entry? {
        if let entry = entry(of: spelling) { return entry }
        let letters = Array(spelling)
        guard letters.count >= 7 else { return nil }
        for split in 3...(letters.count - 3) {
            guard let head = entry(of: String(letters[split...])) else { continue }
            var modifier = entry(of: String(letters[..<split]))
            // "Eksamen-s-oppgave" has an s between its parts.
            if modifier == nil, split > 3, letters[split - 1] == "s" {
                modifier = entry(of: String(letters[..<(split - 1)]))
            }
            guard let modifier else { continue }
            let vector = Self.normalized(zip(head.vector, modifier.vector).map(+))
            return Entry(vector: vector, weight: max(head.weight, modifier.weight))
        }
        return nil
    }

    func entry(of spelling: String) -> Entry? {
        entry(key: Array(("=" + spelling).utf8)) ?? entry(key: SearchStem.stem(SearchWord(spelling)).bytes)
    }

    private func entry(key: [UInt8]) -> Entry? {
        guard var entry = entry(hash: Self.hash(key)) else { return nil }
        for number in "23".utf8 {
            guard let other = self.entry(hash: Self.hash([number] + key)) else { break }
            entry.others.append(other.vector)
        }
        return entry
    }

    private func entry(hash wanted: UInt32) -> Entry? {
        data.withUnsafeBytes { bytes in
            var low = 0
            var high = count
            while low < high {
                let middle = (low + high) / 2
                let isBefore = Self.number(at: hashesAt + middle * 4, in: bytes) < wanted
                if isBefore { low = middle + 1 } else { high = middle }
            }
            guard low < count, Self.number(at: hashesAt + low * 4, in: bytes) == wanted else { return nil }
            let start = vectorsAt + low * dimensions / 2
            let vector = (0..<dimensions).map { value in
                let pair = bytes[start + value / 2]
                return Float(Int(value.isMultiple(of: 2) ? pair & 0xF : pair >> 4) - 8)
            }
            return Entry(vector: Self.normalized(vector), weight: Float(bytes[weightsAt + low]) / 255)
        }
    }

    private static func number(at offset: Int, in bytes: UnsafeRawBufferPointer) -> UInt32 {
        UInt32(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt32.self))
    }

    static func normalized(_ vector: [Float]) -> [Float] {
        let length = vector.reduce(0) { $0 + $1 * $1 }.squareRoot()
        return length > 0 ? vector.map { $0 / length } : vector
    }

    /// FNV-1a.
    package static func hash(_ bytes: [UInt8]) -> UInt32 {
        bytes.reduce(2_166_136_261) { ($0 ^ UInt32($1)) &* 16_777_619 }
    }
}
