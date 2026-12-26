import Foundation

/// What the person typed.
nonisolated struct SearchQuery: Equatable, Sendable {
    /// Fewer letters than this finds nothing, because one letter matches almost everything.
    static let minLetters = 2

    let text: String
    let words: [SearchWord]
    /// Nothing follows the last word yet, so it may be the start of a longer one.
    let endsInsideWord: Bool

    init(_ text: String) {
        self.text = text
        let tokens = SearchTokenizer.tokens(in: text)
        words = tokens.map(\.word)
        endsInsideWord = tokens.last?.range.upperBound == text.endIndex
    }

    /// Case, accents and spaces between the words make no other search.
    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.words == rhs.words && lhs.endsInsideWord == rhs.endsInsideWord
    }

    var isSearchable: Bool {
        words.reduce(0) { $0 + $1.count } >= Self.minLetters
    }
}
