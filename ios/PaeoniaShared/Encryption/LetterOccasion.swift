import Foundation

/// The moment an "Open when" letter is for, as it stands on the envelope. The recipient reads it
/// before opening, so it is sealed apart from the letter, with the key both partners have.
package nonisolated enum LetterOccasion: Hashable, Sendable {
    case missMe
    case cantSleep
    case badDay
    case celebrate
    /// The author's own line, as they are writing it.
    case own(String)

    package static let suggested: [LetterOccasion] = [.missMe, .cantSleep, .badDay, .celebrate]
    /// In Unicode scalars, so the longest line fits `sealedBytes` in every script.
    package static let maxOwnLength = 60
    /// Every envelope is padded to this size, so the server can't tell the moments apart.
    static let sealedBytes = 256

    private static let ownPrefix = "own:"
    private static let keyPrefix = "key:"

    /// Nil for a moment this version doesn't know.
    package init?(wire: String) {
        // By scalar, because an accent or skin tone that starts the line joins the prefix's last character.
        let scalars = wire.unicodeScalars
        if scalars.starts(with: Self.ownPrefix.unicodeScalars) {
            self = .own(String(scalars.dropFirst(Self.ownPrefix.unicodeScalars.count)))
            return
        }
        guard let known = Self.suggested.first(where: { $0.wire == wire }) else { return nil }
        self = known
    }

    /// The suggested moments travel as a key, so each partner reads them in their own language.
    package var wire: String {
        switch self {
        case .missMe: Self.keyPrefix + "miss_me"
        case .cantSleep: Self.keyPrefix + "cant_sleep"
        case .badDay: Self.keyPrefix + "bad_day"
        case .celebrate: Self.keyPrefix + "celebrate"
        case let .own(line): Self.ownPrefix + line
        }
    }

    /// As it is sent: an own line on one line, without the spaces around it.
    package var settled: LetterOccasion {
        guard case let .own(line) = self else { return self }
        return .own(line.split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }

    /// The bytes to seal, all the same length. Nil for an own line that is empty or too long.
    var padded: String? {
        let settled = settled
        if case let .own(line) = settled, line.isEmpty || line.unicodeScalars.count > Self.maxOwnLength { return nil }
        let wire = settled.wire
        guard wire.utf8.count <= Self.sealedBytes else { return nil }
        return wire + String(repeating: " ", count: Self.sealedBytes - wire.utf8.count)
    }

    /// What `padded` holds. Nil for a moment this version doesn't know.
    package init?(padded: String) {
        var wire = padded
        while wire.last == " " { wire.removeLast() }
        guard let occasion = Self(wire: wire), occasion.padded == padded else { return nil }
        self = occasion
    }
}

/// Stored and decoded as its wire text.
nonisolated extension LetterOccasion: Codable {
    package init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        guard let occasion = Self(wire: try container.decode(String.self)) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "unknown letter occasion")
        }
        self = occasion
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(wire)
    }
}
