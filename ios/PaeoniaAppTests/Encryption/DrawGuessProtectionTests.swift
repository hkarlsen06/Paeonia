import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

/// Alice draws and Bob guesses. Each test plays the server by copying what `protect` sent into
/// the row shape `backend/convex/drawAndGuess.ts` returns, then reads it through `reveal`.
struct DrawGuessProtectionTests {
    private typealias Row = [String: Any]

    private struct Couple {
        let alice: PaeoniaEncryption
        let bob: PaeoniaEncryption
        let aliceID: String
        let bobID: String

        init() throws {
            (alice, bob) = try EncryptionFixture.makePair()
            let identity = try alice.requireIdentity()
            aliceID = identity.userID.encryptionID
            bobID = try #require(identity.partnerID).encryptionID
        }
    }

    private static let marker = "zebra crossing"

    private static func protect(_ path: String, _ arguments: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        var arguments = arguments
        try DrawGuessProtection.protect(path: path, arguments: &arguments, encryption: encryption)
        return arguments
    }

    private static func reveal(_ path: String, _ value: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        var value = value
        try DrawGuessProtection.reveal(path: path, value: &value, encryption: encryption)
        return value
    }

    private static func wire(_ value: Any) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: value)
        return try #require(String(data: data, encoding: .utf8))
    }

    private struct Pick {
        let round: String
        let game: String
        let args: Row
    }

    private func pick(_ couple: Couple, word: String = marker, history: Row? = nil) throws -> Pick {
        let round = UUID().encryptionID
        let game = UUID().encryptionID
        var args: Row = [
            "p_game_id": game, "p_round_id": round, "p_choice": "hard", "p_language": "en", "p_word": word,
            "p_client_operation_id": UUID().encryptionID,
        ]
        if let history { args["p_word_history"] = history }
        return Pick(round: round, game: game, args: try Self.protect("drawAndGuess:pick_draw_word", args, couple.alice))
    }

    private func guess(
        _ couple: Couple, round: String, text: String, operation: String = UUID().encryptionID
    ) throws -> Row {
        try Self.protect("drawAndGuess:submit_guess", [
            "p_round_id": round, "p_guess": text, "p_client_operation_id": operation, "p_hints_used": 0,
        ], couple.bob)
    }

    private func roundRow(_ couple: Couple, picked: Pick, attempts: [Row]) throws -> Row {
        let word = try #require(picked.args["p_sealed_word"] as? String)
        let rows = try attempts.map { guess -> Row in
            [
                "id": try #require(guess["p_guess_id"]), "user_id": couple.bobID, "text": NSNull(),
                "sealed_text": try #require(guess["p_sealed_guess"]), "correct": false,
                "created_at": "2026-12-14T00:00:00.000Z",
            ]
        }
        return [
            "id": picked.round, "round_number": 1, "drawer_user_id": couple.aliceID, "guesser_user_id": couple.bobID,
            "state": "guessing", "difficulty": "hard", "word": NSNull(), "sealed_word": word,
            "points": 3, "drawing_accessibility_text": NSNull(), "attempts": rows,
        ]
    }

    @Test func aPickSealsTheWordAndHistoryAndTheGuesserMatchesItsTagWithoutTheServerSeeingEither() throws {
        let couple = try Couple()
        let history: Row = ["v": 1, "words": ["en": ["hard": ["zebra-crossing"]]]]
        let picked = try pick(couple, word: "  Zebra   Crossing ", history: history)
        let args = picked.args
        #expect(args["p_word"] == nil && args["p_word_history"] == nil)
        #expect(try !Self.wire(args).contains("ebra"))
        let tag = try #require(args["p_word_tag"] as? String)
        #expect(tag.count == 64)

        let right = try guess(couple, round: picked.round, text: Self.marker)
        let wrong = try guess(couple, round: picked.round, text: "zebra")
        #expect(right["p_guess_tag"] as? String == tag)
        #expect(wrong["p_guess_tag"] as? String != tag)
        #expect(right["p_guess"] == nil)
        #expect(try !Self.wire(right).contains("zebra"))
        // The code is per round, so the same word never gives the server a repeated value.
        #expect(try pick(couple).args["p_word_tag"] as? String != tag)

        // Only Alice can open her own history.
        let sealedHistory = try #require(args["p_sealed_word_history"] as? String)
        let binding = DrawGuessProtection.historyBinding(
            gameID: try #require(UUID(uuidString: picked.game)),
            revision: try #require(UUID(uuidString: picked.round))
        )
        let opened = try DrawAndGuessWordHistory(data: couple.alice.open(sealedHistory, for: binding))
        #expect(opened.words["en"]?["hard"] == ["zebra-crossing"])
        #expect(throws: (any Error).self) { try couple.bob.open(sealedHistory, for: binding) }
    }

    @Test func aRetriedGuessSealsTheSameBytesUnderItsOperationID() throws {
        let couple = try Couple()
        let picked = try pick(couple)
        let operation = UUID().encryptionID
        let first = try guess(couple, round: picked.round, text: "zebra", operation: operation)
        let again = try guess(couple, round: picked.round, text: "zebra", operation: operation)
        #expect(first["p_guess_id"] as? String == operation)
        #expect(first["p_sealed_guess"] as? String == again["p_sealed_guess"] as? String)
    }

    @Test func bothPartnersReadTheRoundWordAndGuessesAndNeverATag() throws {
        let couple = try Couple()
        let picked = try pick(couple)
        let miss = try guess(couple, round: picked.round, text: "Zebra")
        let state: Row = [
            "user_id": couple.bobID, "current_round": try roundRow(couple, picked: picked, attempts: [miss]),
            "recent_rounds": [Row](), "choices": NSNull(), "word_offer": NSNull(),
        ]
        for reader in [couple.alice, couple.bob] {
            var own = state
            own["user_id"] = try reader.requireIdentity().userID.encryptionID
            let opened = try #require(Self.reveal("drawAndGuess:get_draw_and_guess", own, reader) as? Row)
            let round = try #require(opened["current_round"] as? Row)
            #expect(round["word"] as? String == Self.marker)
            #expect(round["sealed_word"] == nil)
            let attempts = try #require(round["attempts"] as? [Row])
            #expect(attempts.map { $0["text"] as? String } == ["zebra"])
        }
    }

    @Test func aRoundRefusesPlaintextAWordFromTheWrongDrawerAndServerChoices() throws {
        let couple = try Couple()
        let picked = try pick(couple)
        var round = try roundRow(couple, picked: picked, attempts: [])
        let path = "drawAndGuess:get_draw_and_guess"
        func state(_ round: Row, choices: Any = NSNull()) -> Row {
            ["user_id": couple.bobID, "current_round": round, "recent_rounds": [Row](), "choices": choices]
        }

        var plain = round
        plain["word"] = Self.marker
        plain["sealed_word"] = nil
        #expect(throws: (any Error).self) { try Self.reveal(path, state(plain), couple.bob) }

        round["drawer_user_id"] = couple.bobID
        round["guesser_user_id"] = couple.aliceID
        #expect(throws: (any Error).self) { try Self.reveal(path, state(round), couple.bob) }

        let honest = try roundRow(couple, picked: picked, attempts: [])
        let offered: [Row] = [["difficulty": "easy", "word_id": "cat", "word": "cat", "points": 1]]
        #expect(throws: (any Error).self) { try Self.reveal(path, state(honest, choices: offered), couple.bob) }
    }

    @Test func aWordSealedWithoutTheFixedPaddingIsRefused() throws {
        let couple = try Couple()
        let round = UUID()
        let binding = ContentBinding(
            DrawGuessProtection.wordKind, object: round.encryptionID, revision: round.encryptionID
        )
        let short = try couple.alice.sealText(Self.marker, for: binding)
        #expect(throws: (any Error).self) {
            try DrawGuessProtection.openWord(short, roundID: round, drawer: couple.alice.requireIdentity().userID,
                                             encryption: couple.bob)
        }
    }

    @Test func theDrawerPicksTheSameThreeWordsOnEveryReadAndSkipsTheirHistoryAndRecentRounds() throws {
        let couple = try Couple()
        let entries = ["easy": ["cat", "dog"], "medium": ["kite", "lamp"], "hard": ["zebra crossing", "volcano"]]
            .flatMap { difficulty, words in
                words.map {
                    let key = $0.replacingOccurrences(of: " ", with: "-")
                    return DrawGuessWords.Entry(id: key, text: $0, difficulty: difficulty)
                }
            }
        let me = try couple.alice.requireIdentity().userID
        let game = UUID()
        let history = DrawAndGuessWordHistory(words: ["en": ["easy": ["cat"]]])
        func offer(_ turn: Int) throws -> DrawGuessWords.Offer {
            try DrawGuessWords.offer(
                .init(user: me, game: game, number: turn, language: "en"), history: history,
                recentWords: ["Zebra Crossing"], encryption: couple.alice, entries: entries
            )
        }
        let first = try offer(4)
        let words = first.choices.map { $0["word"] as? String }
        let again = try offer(4)
        #expect(words == again.choices.map { $0["word"] as? String })
        #expect(first.choices.map { $0["difficulty"] as? String } == ["easy", "medium", "hard"])
        #expect(words[0] == "dog")
        #expect(words[2] == "volcano")
        #expect(first.next.words["en"]?["easy"] == ["cat", "dog"])
        #expect(first.next.words["en"]?["hard"] == ["volcano", "zebra-crossing"])

        // Every easy word was used: the difficulty starts over.
        let full = DrawAndGuessWordHistory(words: ["en": ["easy": ["cat", "dog"]]])
        let reset = try DrawGuessWords.offer(
            .init(user: me, game: game, number: 5, language: "en"), history: full,
            recentWords: [], encryption: couple.alice, entries: entries
        )
        #expect(reset.next.words["en"]?["easy"]?.count == 1)
    }

    @Test func theDrawersOfferComesFromTheBundledCatalogAndTheirSealedHistory() throws {
        let couple = try Couple()
        let gameID = UUID().encryptionID
        let previousRound = UUID()
        let sealedHistory = try couple.alice.seal(
            DrawAndGuessWordHistory(words: ["en": ["easy": ["cat"]]]).encoded(),
            for: DrawGuessProtection.historyBinding(gameID: try #require(UUID(uuidString: gameID)),
                                                       revision: previousRound)
        )
        let state: Row = [
            "user_id": couple.aliceID, "current_round": NSNull(), "recent_rounds": [Row](), "choices": NSNull(),
            "settings": ["language": "en"],
            "game": ["id": gameID, "turn_number": 3, "turn_user_id": couple.aliceID, "state": "choosing_word"],
            "word_offer": ["game_id": gameID, "turn_number": 3,
                           "history": ["revision": previousRound.encryptionID, "sealed": sealedHistory]],
        ]
        let opened = try #require(Self.reveal("drawAndGuess:get_draw_and_guess", state, couple.alice) as? Row)
        let choices = try #require(opened["choices"] as? [Row])
        #expect(choices.map { $0["points"] as? Int } == [1, 2, 3])
        #expect(!choices.contains { $0["word_id"] as? String == "cat" })
        #expect(opened["word_offer"] == nil)
        let next = try DrawAndGuessWordHistory(json: #require(opened["next_word_history"] as? Row))
        #expect(next.words["en"]?["easy"]?.contains("cat") == true)
        let decoded = try JSONDecoder().decode(
            NextHistoryOnly.self, from: JSONSerialization.data(withJSONObject: opened)
        )
        #expect(decoded.nextWordHistory == next)

        // The history is Alice's alone, and the offer is only for the person whose turn it is.
        var bobs = state
        bobs["user_id"] = couple.bobID
        #expect(throws: (any Error).self) { try Self.reveal("drawAndGuess:get_draw_and_guess", bobs, couple.bob) }
    }

}

extension DrawGuessProtectionTests {
    @Test func historyRecordsAndFavoritesOpenTheWordAndGuessesForTheRightRound() throws {
        let couple = try Couple()
        let picked = try pick(couple)
        let miss = try guess(couple, round: picked.round, text: "zebra")
        let sealedWord = try #require(picked.args["p_sealed_word"] as? String)
        let guessID = try #require(miss["p_guess_id"] as? String)
        let sealedGuess = try #require(miss["p_sealed_guess"] as? String)
        let history: Row = [
            "id": picked.round, "drawer_user_id": couple.aliceID, "guesser_user_id": couple.bobID, "word": NSNull(),
            "sealed_word": sealedWord, "guesses": [Any](), "drawing_accessibility_text": NSNull(),
            "sealed_guesses": [["id": guessID, "text": NSNull(), "sealed_text": sealedGuess]],
        ]
        let page = try #require(Self.reveal(
            "drawAndGuess:get_draw_and_guess_history",
            ["rounds": [history], "next_before_round_number": NSNull()], couple.bob
        ) as? Row)
        let round = try #require((page["rounds"] as? [Row])?.first)
        #expect(round["word"] as? String == Self.marker)
        #expect(round["guesses"] as? [String] == ["zebra"])
        #expect(round["sealed_guesses"] == nil)

        let records = try #require(Self.reveal("drawAndGuess:get_draw_and_guess_records", ["partners": [[
            "user_id": couple.bobID, "fastest_solve_word": NSNull(),
            "fastest_solve_sealed_word": ["round_id": picked.round, "drawer_user_id": couple.aliceID,
                                          "sealed_word": sealedWord],
        ] as Row]], couple.bob) as? Row)
        #expect((records["partners"] as? [Row])?.first?["fastest_solve_word"] as? String == Self.marker)

        let favorites = try #require(Self.reveal("favorites:get_favorite_summaries", [
            ["kind": "game_round", "target_id": picked.round, "summary": [
                "title": NSNull(), "sealed_title": sealedWord, "title_round_id": picked.round,
                "title_author": couple.aliceID, "number": 1,
            ] as Row] as Row,
            ["kind": "daily_answer", "summary": ["answer_text": "untouched"]] as Row,
        ], couple.bob) as? [Row])
        #expect((favorites[0]["summary"] as? Row)?["title"] as? String == Self.marker)
        #expect((favorites[0]["summary"] as? Row)?["sealed_title"] == nil)
        #expect((favorites[1]["summary"] as? Row)?["answer_text"] as? String == "untouched")

        var moved = history
        moved["id"] = UUID().encryptionID
        #expect(throws: (any Error).self) { try DrawGuessProtection.revealHistoryRound(moved, encryption: couple.bob) }
    }

    private struct NextHistoryOnly: Decodable {
        let nextWordHistory: DrawAndGuessWordHistory?

        enum CodingKeys: String, CodingKey {
            case nextWordHistory = "next_word_history"
        }
    }
}
