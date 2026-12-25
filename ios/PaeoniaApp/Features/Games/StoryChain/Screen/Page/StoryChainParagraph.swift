import SwiftUI

/// Marks a piece of the paragraph with the line and word it belongs to. The
/// renderer reads it back to write a line in word by word and to find where each
/// line sits for taps.
nonisolated struct StoryChainLineTag: TextAttribute {
    let lineID: UUID
    let wordIndex: Int
    let wordCount: Int
}

/// Marks the caret after the partner's draft. The text keeps its place and `StoryChainCaret` draws it.
nonisolated struct StoryChainCaretTag: TextAttribute {}

/// One piece of the paragraph with one style. A word that holds the dared word
/// splits into up to three pieces, and all of them carry the same tag.
struct StoryChainParagraphSegment: Equatable {
    enum Role: Equatable {
        case opening
        case mine
        case partner
        case ghost
        case ghostOverflow
        case caret
    }

    var string: String
    var role: Role
    /// The line this piece belongs to. Nil for the opening, the draft and the caret.
    var lineID: UUID?
    var wordIndex = 0
    var wordCount = 0
    var isDared = false
}

/// Builds the story as one flowing paragraph: the opening, then every line with a
/// space after it, then the partner's draft and its caret.
enum StoryChainParagraph {
    /// The caret is a thin vertical bar.
    static let caret = "|"

    /// The pieces of the paragraph in reading order.
    static func segments(for content: StoryChainPageContent) -> [StoryChainParagraphSegment] {
        var result: [StoryChainParagraphSegment] = []
        if let opening = content.opening, !opening.isEmpty {
            result.append(StoryChainParagraphSegment(string: opening + " ", role: .opening))
        }
        for line in content.lines {
            result.append(contentsOf: segments(for: line, splitsWords: line.id == content.arrivingLineID))
        }
        if let ghost = content.ghost {
            if !ghost.text.isEmpty {
                if let start = StoryChainRules.overflowStart(in: ghost.text) {
                    result.append(StoryChainParagraphSegment(
                        string: flattened(String(ghost.text[..<start])), role: .ghost
                    ))
                    result.append(StoryChainParagraphSegment(
                        string: flattened(String(ghost.text[start...])), role: .ghostOverflow
                    ))
                } else {
                    result.append(StoryChainParagraphSegment(string: flattened(ghost.text), role: .ghost))
                }
            }
            result.append(StoryChainParagraphSegment(string: caret, role: .caret))
        }
        return result
    }

    /// The pieces of one line. Its last word keeps the space that follows the line. Only a line that
    /// writes itself in needs `splitsWords`. Every piece costs time each time the partner types a letter.
    static func segments(for line: StoryChainPageLine, splitsWords: Bool) -> [StoryChainParagraphSegment] {
        let characters = Array(line.text + " ")
        let words = splitsWords ? StoryChainWords.ranges(in: characters) : [0..<characters.count]
        let dared = StoryChainDareRange.characterRange(of: line.usedDare, in: line.text)
        var result: [StoryChainParagraphSegment] = []
        for (index, word) in words.enumerated() {
            for piece in pieces(of: word, dared: dared) {
                result.append(StoryChainParagraphSegment(
                    string: String(characters[piece.range]),
                    role: line.isMine ? .mine : .partner,
                    lineID: line.id,
                    wordIndex: index,
                    wordCount: words.count,
                    isDared: piece.isDared
                ))
            }
        }
        return result
    }

    /// Cuts a word where the dared range starts and ends.
    static func pieces(of word: Range<Int>, dared: Range<Int>?) -> [(range: Range<Int>, isDared: Bool)] {
        guard let dared else { return [(word, false)] }
        let lower = min(max(dared.lowerBound, word.lowerBound), word.upperBound)
        let upper = min(max(dared.upperBound, word.lowerBound), word.upperBound)
        guard lower < upper else { return [(word, false)] }
        var result: [(range: Range<Int>, isDared: Bool)] = []
        if word.lowerBound < lower { result.append((word.lowerBound..<lower, false)) }
        result.append((lower..<upper, true))
        if upper < word.upperBound { result.append((upper..<word.upperBound, false)) }
        return result
    }

    /// Line breaks in a draft become spaces, so the draft keeps flowing in the paragraph.
    static func flattened(_ draft: String) -> String {
        String(draft.map { $0.isNewline ? " " : $0 })
    }

    /// The paragraph as one `Text`. SwiftUI joins the pieces through string
    /// interpolation, which keeps each piece's style and tag. Text addition
    /// (`+`) is deprecated.
    static func text(from segments: [StoryChainParagraphSegment]) -> Text {
        guard !segments.isEmpty else { return Text(verbatim: "") }
        return Text.joined(segments.map(\.styledText))
    }

    static func text(for content: StoryChainPageContent) -> Text {
        text(from: segments(for: content))
    }
}

extension StoryChainParagraphSegment {
    var ink: Color {
        switch role {
        case .opening: .paeoniaTextSecondary
        case .mine: StoryChainPageStyle.mineInk
        case .partner, .caret: StoryChainPageStyle.partnerInk
        case .ghost: StoryChainPageStyle.partnerInk.opacity(StoryChainPageStyle.ghostOpacity)
        case .ghostOverflow: .paeoniaErrorText
        }
    }

    var styledText: Text {
        var text = Text(verbatim: string).foregroundStyle(ink)
        if role == .opening {
            text = text.italic()
        }
        if isDared {
            text = text.underline(true, pattern: .solid, color: Color.paeoniaCelebration)
        }
        if let lineID {
            text = text.customAttribute(StoryChainLineTag(lineID: lineID, wordIndex: wordIndex, wordCount: wordCount))
        }
        if role == .caret {
            text = text.customAttribute(StoryChainCaretTag())
        }
        return text
    }
}
