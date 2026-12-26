import Foundation

/// A word as Search compares it: lowercased, without accents, and with æ, ø and å written the way
/// people type them on a keyboard that lacks them. "Kjøre", "kjore" and "KJØRE" are one word.
package struct SearchWord: Hashable, Sendable {
    package let bytes: [UInt8]

    package init(_ text: some StringProtocol) {
        bytes = Self.fold(text)
    }

    init(bytes: [UInt8]) {
        self.bytes = bytes
    }

    package var count: Int { bytes.count }
    package var text: String { String(bytes: bytes, encoding: .utf8) ?? "" }

    /// Letters that are no accented form of another to the system, and the joiners inside emoji.
    private static let lettersOfTheirOwn: [Unicode.Scalar: String] = [
        "ø": "o", "Ø": "o", "æ": "ae", "Æ": "ae", "ß": "ss", "ð": "d", "đ": "d", "ł": "l",
        "\u{FE0F}": "", "\u{200D}": "",
    ]

    private static func fold(_ text: some StringProtocol) -> [UInt8] {
        var folded: [UInt8] = []
        folded.reserveCapacity(text.utf8.count)
        if text.utf8.allSatisfy({ $0 < 0x80 }) {
            for byte in text.utf8 { folded.append(byte >= 0x41 && byte <= 0x5A ? byte | 0x20 : byte) }
        } else {
            let plain = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
            for scalar in plain.unicodeScalars {
                folded.append(contentsOf: (lettersOfTheirOwn[scalar] ?? String(scalar)).utf8)
            }
        }
        return collapsingDoubleA(folded)
    }

    /// "paa" is how "på" is typed without the letter, and å has already become a.
    private static func collapsingDoubleA(_ bytes: [UInt8]) -> [UInt8] {
        let letter = UInt8(ascii: "a")
        let hasDouble = zip(bytes, bytes.dropFirst()).contains { $0 == letter && $1 == letter }
        guard bytes.count > 2, hasDouble else { return bytes }
        var result: [UInt8] = []
        for byte in bytes where !(byte == letter && result.last == letter) { result.append(byte) }
        return result
    }
}

/// One word of a text and where it stands in it.
package struct SearchToken: Sendable {
    package let word: SearchWord
    /// Lowercased, with its accents. "Båt" is a boat and "bat" an animal, though both are the word "bat".
    package let spelling: String
    package let range: Range<String.Index>
}

package enum SearchTokenizer {
    /// Runs of letters and digits, and each emoji on its own.
    package static func tokens(in text: String) -> [SearchToken] {
        var tokens: [SearchToken] = []
        var start: String.Index?
        func add(_ range: Range<String.Index>) {
            let spelling = text[range].lowercased().precomposedStringWithCanonicalMapping
            tokens.append(SearchToken(word: SearchWord(text[range]), spelling: spelling, range: range))
        }
        func close(at end: String.Index) {
            guard let from = start else { return }
            add(from..<end)
            start = nil
        }
        var index = text.startIndex
        while index < text.endIndex {
            let character = text[index]
            let next = text.index(after: index)
            if character.isLetter || character.isNumber {
                if start == nil { start = index }
            } else {
                close(at: index)
                if character.isEmoji {
                    add(index..<next)
                }
            }
            index = next
        }
        close(at: text.endIndex)
        return tokens
    }
}

private extension Character {
    var isEmoji: Bool {
        guard let first = unicodeScalars.first else { return false }
        return first.properties.isEmojiPresentation || (first.properties.isEmoji && unicodeScalars.count > 1)
    }
}

/// Comparing the bytes of two folded words.
extension [UInt8] {
    func ends(with other: [UInt8]) -> Bool {
        count >= other.count && self[(count - other.count)...].elementsEqual(other)
    }

    func containsRun(_ other: [UInt8]) -> Bool {
        guard let first = other.first, count >= other.count else { return false }
        for start in 0...(count - other.count) where self[start] == first {
            if self[start..<start + other.count].elementsEqual(other) { return true }
        }
        return false
    }

    /// How many letters to add, remove, change or swap to get from one word to the other, or nil
    /// when it takes more than `limit`.
    func distance(to other: [UInt8], atMost limit: Int) -> Int? {
        if self == other { return 0 }
        guard abs(count - other.count) <= limit else { return nil }
        var beforeLast = [Int](repeating: 0, count: other.count + 1)
        var last = [Int](0...other.count)
        for row in 1...Swift.max(1, count) where row <= count {
            var line = [row] + [Int](repeating: 0, count: other.count)
            var smallest = row
            for column in 1...Swift.max(1, other.count) where column <= other.count {
                let cost = self[row - 1] == other[column - 1] ? 0 : 1
                line[column] = Swift.min(last[column] + 1, line[column - 1] + 1, last[column - 1] + cost)
                if row > 1, column > 1, self[row - 1] == other[column - 2], self[row - 2] == other[column - 1] {
                    line[column] = Swift.min(line[column], beforeLast[column - 2] + 1)
                }
                smallest = Swift.min(smallest, line[column])
            }
            if smallest > limit { return nil }
            beforeLast = last
            last = line
        }
        return last[other.count] <= limit ? last[other.count] : nil
    }
}
