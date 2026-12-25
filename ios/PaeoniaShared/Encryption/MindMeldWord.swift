import Foundation

/// The first rule a typed word breaks. The server checks the same rules again.
package nonisolated enum MindMeldWordIssue: Equatable, Sendable {
    case tooLong
    case tooManyWords
    case noLetters
    /// A character other than letters, marks, numbers, spaces, hyphens and apostrophes.
    case badCharacters
    /// The same word, by match key, was already said in this game. Holds the
    /// earlier word as it was said.
    case repeatOf(String)
}

/// The rules for a Mind Meld word: what is allowed, the match key, and how two
/// words compare. `matchKey`, `stemKey` and `outcome` must give the same
/// results as `backend/convex/lib/mindMeld.ts`. Shared, because
/// `WordGameProtection` seals and tags words before they leave the phone.
package nonisolated enum MindMeldWord {
    package static let maxLength = 30
    package static let maxWords = 3

    /// The word trimmed, with single spaces between words and the typed case kept.
    package static func normalized(_ text: String) -> String {
        text.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// The first rule the word breaks, or nil when it is fine. An empty field
    /// also gives nil, and the caller does not let it lock in.
    /// `used` maps the match key of each word said in this game's revealed
    /// rounds to that word as it was said (`RemoteMindMeldGame.usedWords`).
    package static func validate(_ text: String, used: [String: String]) -> MindMeldWordIssue? {
        let word = normalized(text)
        guard !word.isEmpty else { return nil }
        // Code points, as the server counts them.
        if word.unicodeScalars.count > maxLength {
            return .tooLong
        }
        if word.split(separator: " ").count > maxWords {
            return .tooManyWords
        }
        if !word.unicodeScalars.allSatisfy(isAllowed) {
            return .badCharacters
        }
        // A few letters, such as the Greek ypogegrammeni, are accents once
        // normalized and leave an empty key, as on the server.
        if !word.unicodeScalars.contains(where: isLetter) || matchKey(word).isEmpty {
            return .noLetters
        }
        return used[matchKey(word)].map(MindMeldWordIssue.repeatOf)
    }

    /// What the server compares (`matchKey` in `backend/convex/lib/mindMeld.ts`,
    /// in the same order): Unicode NFKC, lowercase and NFD, then æ, ø and the
    /// letters a and o with a ring or diaeresis behind them spelled out, then
    /// accents removed and only letters and numbers kept. "Ice cream",
    /// "ice-cream" and "icecream" share a key, and so do "Blåbær" and "blaabaer".
    package static func matchKey(_ text: String) -> String {
        let lowered = text.precomposedStringWithCompatibilityMapping.lowercased()
        let scalars = Array(lowered.decomposedStringWithCanonicalMapping.unicodeScalars)
        var key = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() where !isMark(scalar) {
            let marks = scalars[(index + 1)...].prefix(while: isMark)
            switch scalar {
            case "æ": key.append(contentsOf: "ae".unicodeScalars)
            case "ø": key.append(contentsOf: "oe".unicodeScalars)
            case "a" where marks.contains("\u{030A}"): key.append(contentsOf: "aa".unicodeScalars)
            case "a" where marks.contains("\u{0308}"): key.append(contentsOf: "ae".unicodeScalars)
            case "o" where marks.contains("\u{0308}"): key.append(contentsOf: "oe".unicodeScalars)
            default:
                if isLetter(scalar) || isNumber(scalar) { key.append(scalar) }
            }
        }
        return String(key)
    }

    /// How a revealed round ended, as `sealedRoundOutcome` on the server decides it.
    package enum Outcome: String, Sendable {
        case match, near, miss
    }

    private static let stemEndings: [(ending: String, replacement: String)] = [
        ("ingen", ""), ("inger", ""), ("ings", ""), ("ing", ""), ("ende", ""), ("ene", ""), ("ane", ""),
        ("ers", ""), ("ies", "y"), ("es", ""), ("er", ""), ("en", ""), ("et", ""), ("ed", ""),
        ("s", ""), ("a", ""), ("e", ""),
    ]

    /// `stemKey` on the server: drops the first ending that leaves at least 3
    /// characters, then one letter of a doubled last letter. Counts code points.
    package static func stemKey(_ key: String) -> String {
        let scalars = Array(key.unicodeScalars)
        var stem = scalars
        for (ending, replacement) in stemEndings {
            let end = Array(ending.unicodeScalars)
            if scalars.count - end.count >= 3, scalars.suffix(end.count).elementsEqual(end) {
                stem = Array(scalars.dropLast(end.count)) + Array(replacement.unicodeScalars)
                break
            }
        }
        if stem.count > 3, stem[stem.count - 1] == stem[stem.count - 2] {
            stem.removeLast()
        }
        var text = String.UnicodeScalarView()
        text.append(contentsOf: stem)
        return String(text)
    }

    /// True when two keys are equal or one added, removed or changed code point apart.
    static func editDistanceAtMostOne(_ first: String, _ second: String) -> Bool {
        let x = Array(first.unicodeScalars), y = Array(second.unicodeScalars)
        let (short, long) = x.count <= y.count ? (x, y) : (y, x)
        guard long.count - short.count <= 1 else { return false }
        var index = 0
        while index < short.count, short[index] == long[index] {
            index += 1
        }
        let rest = short.count == long.count ? index + 1 : index
        return short.dropFirst(min(rest, short.count)).elementsEqual(long.dropFirst(index + 1))
    }

    /// `sealedRoundOutcome` on the server, from two words as typed.
    package static func outcome(_ first: String, _ second: String) -> Outcome {
        let one = matchKey(first), other = matchKey(second)
        if one == other { return .match }
        if stemKey(one) == stemKey(other) { return .near }
        let long = one.unicodeScalars.count >= 5 && other.unicodeScalars.count >= 5
        return long && editDistanceAtMostOne(one, other) ? .near : .miss
    }

    private static func isLetter(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .uppercaseLetter, .lowercaseLetter, .titlecaseLetter, .modifierLetter, .otherLetter: true
        default: false
        }
    }

    private static func isNumber(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .decimalNumber, .letterNumber, .otherNumber: true
        default: false
        }
    }

    private static func isMark(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: true
        default: false
        }
    }

    private static func isAllowed(_ scalar: Unicode.Scalar) -> Bool {
        isLetter(scalar) || isMark(scalar) || isNumber(scalar)
            || scalar == " " || scalar == "-" || scalar == "'" || scalar == "\u{2019}"
    }
}
