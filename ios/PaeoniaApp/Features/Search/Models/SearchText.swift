import SwiftUI

/// How a match's lines show the words that matched.
nonisolated enum SearchText {
    static func has(_ words: Set<SearchWord>, in text: String) -> Bool {
        !words.isEmpty && SearchTokenizer.tokens(in: text).contains { words.contains($0.word) }
    }

    /// The part of the text that holds the most of the matched words, cut at word breaks, with "…"
    /// where it was cut. Whitespace is collapsed. Text that fits is returned whole.
    static func snippet(of text: String, words: Set<SearchWord>, maxLength: Int = 140) -> String {
        let flat = text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard flat.count > maxLength else { return flat }
        let tokens = SearchTokenizer.tokens(in: flat).map { token in
            let start = flat.distance(from: flat.startIndex, to: token.range.lowerBound)
            return (word: token.word, start: start, range: token.range)
        }
        let matches = tokens.filter { words.contains($0.word) }
        // A little lead-in before the first match.
        let reach = maxLength - maxLength / 4
        let best = matches.map { first in
            (first, Set(matches.filter { $0.start >= first.start && $0.start < first.start + reach }.map(\.word)).count)
        }.max { ($0.1, -$0.0.start) < ($1.1, -$1.0.start) }?.0.start ?? 0

        let start = max(0, min(best - maxLength / 4, flat.count - maxLength))
        let from = tokens.first { $0.start >= start }?.range.lowerBound ?? flat.startIndex
        let limit = flat.index(from, offsetBy: maxLength, limitedBy: flat.endIndex) ?? flat.endIndex
        let to = limit == flat.endIndex ? limit : flat[from..<limit].lastIndex(of: " ") ?? limit
        return (from > flat.startIndex && start > 0 ? "…" : "")
            + (start > 0 ? flat[from..<to] : flat[flat.startIndex..<to])
            + (to < flat.endIndex ? "…" : "")
    }

    /// `text` with every matched word marked, for a row's line.
    static func highlighted(_ text: String, words: Set<SearchWord>) -> AttributedString {
        var attributed = AttributedString(text)
        guard !words.isEmpty else { return attributed }
        for token in SearchTokenizer.tokens(in: text) where words.contains(token.word) {
            guard let lower = AttributedString.Index(token.range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(token.range.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].inlinePresentationIntent = .stronglyEmphasized
            attributed[lower..<upper].foregroundColor = .paeoniaAccentPrimary
        }
        return attributed
    }
}
