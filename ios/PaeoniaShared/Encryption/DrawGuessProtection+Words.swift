import Foundation

/// The words a person was offered or played, by game language and difficulty. Sealed for that
/// person alone, so neither the server nor the partner can tell what the drawer was offered.
package nonisolated struct DrawAndGuessWordHistory: Codable, Equatable, Sendable {
    package var version = 1

    private enum CodingKeys: String, CodingKey {
        case version = "v"
        case words
    }

    /// Language, then difficulty, then catalog word ids in sorted order.
    package var words: [String: [String: [String]]] = [:]

    package init(words: [String: [String: [String]]] = [:]) {
        self.words = words
    }

    package init(data: Data) throws {
        guard let value = try? JSONDecoder().decode(Self.self, from: data), value.version == 1 else {
            throw ContentProtectionError.malformed
        }
        self = value
    }

    package init(json: [String: Any]) throws {
        try self.init(data: JSONSerialization.data(withJSONObject: json))
    }

    /// Stable bytes, so a retried pick seals the same history.
    package func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(self)
    }
}

/// The three choices of a turn, picked on the drawer's phone from the bundled catalog
/// (`PaeoniaApp/Features/Games/DrawAndGuess/Words`, a copy of `backend/games/words`).
nonisolated enum DrawGuessWords {
    struct Entry: Decodable, Sendable {
        package let id: String
        package let text: String
        package let difficulty: String

        package init(id: String, text: String, difficulty: String) {
            self.id = id
            self.text = text
            self.difficulty = difficulty
        }
    }

    struct Turn {
        package let user: UUID
        package let game: UUID
        package let number: Int
        package let language: String

        package init(user: UUID, game: UUID, number: Int, language: String) {
            self.user = user
            self.game = game
            self.number = number
            self.language = language
        }
    }

    struct Offer {
        /// `RemoteDrawAndGuessChoice` rows, easy to hard.
        let choices: [[String: Any]]
        /// The history with the three offered words and the recent rounds' words added.
        let next: DrawAndGuessWordHistory
    }

    static let offerDomain = "draw_guess_offer"
    static let difficulties = ["easy", "medium", "hard"]
    /// `DIFFICULTY_POINTS` in `backend/convex/lib/gameWords.ts`.
    static let points = ["easy": 1, "medium": 2, "hard": 3]

    private static let catalogs: [String: [Entry]] = {
        var result: [String: [Entry]] = [:]
        for language in ["en", "nb"] {
            guard let url = Bundle.main.url(forResource: "draw-and-guess-words-\(language)", withExtension: "json"),
                  let data = try? Data(contentsOf: url),
                  let catalog = try? JSONDecoder().decode(Catalog.self, from: data), catalog.language == language
            else { continue }
            result[language] = catalog.words
        }
        return result
    }()

    private struct Catalog: Decodable {
        let language: String
        let words: [Entry]
    }

    static func catalog(_ language: String) throws -> [Entry] {
        guard let words = catalogs[language], !words.isEmpty else { throw ContentProtectionError.malformed }
        return words
    }

    /// One word per difficulty, skipping words in the history and the recent rounds. A difficulty
    /// with nothing left starts over, keeping out only the recent rounds. The pair's keyed code of
    /// this turn picks the word, so the choices stay the same across restarts and the drawer's
    /// devices, and the server can't work them out from the public catalog.
    static func offer(
        _ turn: Turn, history: DrawAndGuessWordHistory,
        recentWords: [String], encryption: PaeoniaEncryption, entries: [Entry]? = nil
    ) throws -> Offer {
        let language = turn.language
        let words = try entries ?? catalog(language)
        let recent = Set(recentWords.map(DrawGuessProtection.answer))
        var next = history
        var choices: [[String: Any]] = []
        for difficulty in difficulties {
            let pool = words.filter { $0.difficulty == difficulty }
            guard !pool.isEmpty, let points = points[difficulty] else { throw ContentProtectionError.malformed }
            let played = Set(pool.filter { recent.contains(DrawGuessProtection.answer($0.text)) }.map(\.id))
            var used = Set(history.words[language]?[difficulty] ?? []).union(played)
            var available = pool.filter { !used.contains($0.id) }
            if available.isEmpty {
                used = played
                available = pool.filter { !played.contains($0.id) }
            }
            if available.isEmpty {
                used = []
                available = pool
            }
            let seed = [turn.user.encryptionID, turn.game.encryptionID, String(turn.number), language, difficulty]
                .joined(separator: "\n")
            let code = try encryption.authenticationCode(Data(seed.utf8), domain: offerDomain)
            guard let draw = UInt64(code.prefix(16), radix: 16) else { throw ContentProtectionError.malformed }
            let pick = available[Int(draw % UInt64(available.count))]
            choices.append(["difficulty": difficulty, "word_id": pick.id, "word": pick.text, "points": points])
            used.insert(pick.id)
            next.words[language, default: [:]][difficulty] = used.sorted()
        }
        return Offer(choices: choices, next: next)
    }
}
