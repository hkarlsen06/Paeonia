import Foundation

/// Encrypted games check the text and dare on the phone before queuing the move.
/// The server mirrors these rules in `backend/convex/lib/storyChain.ts`.
/// Lengths count Unicode code points (`unicodeScalars`).
package nonisolated enum StoryChainRules {
    /// A line is 2 to 240 code points after normalizing.
    static let minLineLength = 2
    package static let maxLineLength = 240
    /// The composer shows its counter above this length.
    package static let counterThreshold = 200
    /// The writer may make a line the last one from this line number on.
    static let endFromLine = 8
    /// The story always ends with this line number.
    package static let maxLines = 20
    /// A dare word is one word of this many letters.
    static let dareWordLength = 2...20

    // MARK: Text

    static func isValidLine(_ text: String) -> Bool {
        let count = GameText.length(text)
        return count >= minLineLength && count <= maxLineLength
    }

    /// Where a draft exceeds the normalized line limit, without changing its
    /// spacing. A composed character that crosses the limit is marked whole.
    package static func overflowStart(in text: String) -> String.Index? {
        var count = 0
        var pendingSpace: String.Index?
        for index in text.indices {
            for scalar in text[index].unicodeScalars {
                if GameText.isWhitespace(scalar) {
                    if count > 0, pendingSpace == nil { pendingSpace = index }
                    continue
                }
                if let space = pendingSpace {
                    count += 1
                    pendingSpace = nil
                    if count > maxLineLength { return space }
                }
                count += 1
                if count > maxLineLength { return index }
            }
        }
        return nil
    }

    // MARK: Dare word

    /// The dare word to send, or nil when it is not one word of 2 to 20 letters.
    /// Letters of any script count, so "café" and "smørbrød" work. The result is
    /// in NFC and lowercase.
    package static func normalizedDareWord(_ word: String) -> String? {
        // `collapseWhitespace` trims. It also squeezes inner spaces, but a space is not
        // a letter, so a text with inner spaces still fails the letter test below.
        let folded = GameText.collapseWhitespace(word.precomposedStringWithCanonicalMapping)
            .lowercased()
            .precomposedStringWithCanonicalMapping
        let scalars = folded.unicodeScalars
        guard dareWordLength.contains(scalars.count), scalars.allSatisfy({ isLetter($0) }) else {
            return nil
        }
        return folded
    }

    /// Whether the line contains the dare word, ignoring case. "hunden" and
    /// "gårdshunden" both use "hund". Both sides are compared in NFC, so a word
    /// typed with a combining accent still matches.
    package static func lineUses(_ line: String, dare: String) -> Bool {
        let haystack = Array(matchKey(line).unicodeScalars)
        let needle = Array(matchKey(dare).unicodeScalars)
        guard haystack.count >= needle.count else {
            return false
        }
        // An empty word is in every line, as `String.includes("")` is in JavaScript.
        return (0...(haystack.count - needle.count)).contains { start in
            haystack[start..<(start + needle.count)].elementsEqual(needle)
        }
    }

    // MARK: Ending

    /// The writer may make this line the last one.
    package static func canEnd(lineNumber: Int) -> Bool {
        lineNumber >= endFromLine
    }

    /// This line is always the last one.
    package static func mustEnd(lineNumber: Int) -> Bool {
        lineNumber >= maxLines
    }

    // MARK: Private

    private static func matchKey(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping.lowercased()
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter:
            true
        default:
            false
        }
    }
}

/// What the composer knows about a draft: the text that would be sent and
/// whether it may be sent.
package nonisolated struct StoryChainLineCheck: Equatable, Sendable {
    /// The draft after `GameText.collapseWhitespace`. This is what goes out.
    package let text: String
    /// Code points in `text`.
    package let length: Int
    let isTooShort: Bool
    package let isTooLong: Bool
    /// Whether the draft contains the dare word. Nil when there is no dare.
    package let usesDare: Bool?

    package init(draft: String, dare: String? = nil) {
        let normalized = GameText.collapseWhitespace(draft)
        let count = normalized.unicodeScalars.count
        text = normalized
        length = count
        isTooShort = count < StoryChainRules.minLineLength
        isTooLong = count > StoryChainRules.maxLineLength
        usesDare = dare.map { StoryChainRules.lineUses(normalized, dare: $0) }
    }

    package var canSend: Bool {
        !isTooShort && !isTooLong && usesDare != false
    }

    /// The counter shows from 200 code points on.
    package var showsCounter: Bool {
        length > StoryChainRules.counterThreshold
    }
}
