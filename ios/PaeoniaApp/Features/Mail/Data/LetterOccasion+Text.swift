import Foundation

nonisolated extension LetterOccasion {
    /// A suggested line in this phone's language, or the author's own line as they wrote it.
    var text: String {
        switch self {
        case .missMe: String(localized: .mailOccasionMissMe)
        case .cantSleep: String(localized: .mailOccasionCantSleep)
        case .badDay: String(localized: .mailOccasionBadDay)
        case .celebrate: String(localized: .mailOccasionCelebrate)
        case let .own(line): line.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    var isOwn: Bool {
        if case .own = self { true } else { false }
    }

    /// False for an own line that is empty or still only the start the field came with.
    var isWritten: Bool {
        guard isOwn else { return true }
        let start = String(localized: .mailOccasionOwnStart).trimmingCharacters(in: .whitespacesAndNewlines)
        return !text.isEmpty && text != start
    }

    /// `line` cut to what fits on an envelope, at a whole character.
    static func limited(_ line: String) -> String {
        var cut = line
        while cut.unicodeScalars.count > maxOwnLength { cut.removeLast() }
        return cut
    }
}
