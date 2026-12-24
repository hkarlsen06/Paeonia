import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

private typealias Row = [String: Any]

private func protect(_ path: String, _ source: Row, _ encryption: PaeoniaEncryption) throws -> Row {
    var arguments = source
    try WordGameProtection.protect(path: path, arguments: &arguments, encryption: encryption)
    return arguments
}

private func reveal(_ path: String, _ source: Any, _ encryption: PaeoniaEncryption) throws -> Any {
    var value = source
    try WordGameProtection.reveal(path: path, value: &value, encryption: encryption)
    return value
}

private func json(_ value: Any) throws -> String {
    let data = try JSONSerialization.data(withJSONObject: value, options: .sortedKeys)
    return try #require(String(bytes: data, encoding: .utf8))
}

/// Mind Meld words and their keyed tags.
struct WordGameProtectionTests {
    private let lock = "mindMeld:lock_mind_meld_word"
    private let screen = "mindMeld:get_mind_meld"

    /// The same pairs are in `backend/convex/mindMeldEncryption.test.ts`.
    private static let outcomes: [MindMeldWord.Outcome: [(String, String)]] = [
        .match: [("Ice cream", "ice-cream"), ("Blåbær", "blaabaer"), ("Café", "cafe")],
        .near: [
            ("dogs", "dog"), ("kidnapper", "kidnapping"), ("house", "horse"), ("planet", "plant"),
            ("plant", "planet"), ("fjord", "fjords"), ("number", "numbing"), ("mamma", "mama"),
        ],
        .miss: [("cat", "car"), ("bake", "cake"), ("abcde", "bacde"), ("silent", "listen"), ("volcano", "pizza")],
    ]

    /// `sealedRoundOutcome` in `backend/convex/lib/mindMeld.ts`.
    private func serverOutcome(_ one: Row, _ other: Row) -> MindMeldWord.Outcome {
        func list(_ row: Row, _ key: String) -> [String] { row[key] as? [String] ?? [] }
        if one["exact"] as? String == other["exact"] as? String { return .match }
        if one["stem"] as? String == other["stem"] as? String { return .near }
        if !Set(list(one, "substitute")).isDisjoint(with: list(other, "substitute")) { return .near }
        if let edit = other["edit"] as? String, list(one, "delete").contains(edit) { return .near }
        if let edit = one["edit"] as? String, list(other, "delete").contains(edit) { return .near }
        return .miss
    }

    private func tags(_ word: String, round: String, _ encryption: PaeoniaEncryption) throws -> Row {
        let user = try encryption.requireIdentity().userID
        return try WordGameProtection.wordTags(key: MindMeldWord.matchKey(word), round: round, user: user) {
            try encryption.authenticationCode(Data($0.utf8), domain: $1)
        }
    }

    private func arguments(_ round: UUID, _ word: String, operation: UUID = UUID()) -> Row {
        ["p_round_id": round.uuidString, "p_word": word, "p_client_operation_id": operation.uuidString]
    }

    private func sealed(
        _ round: UUID, _ word: String, _ operation: UUID, _ encryption: PaeoniaEncryption
    ) throws -> Any {
        try #require(try protect(lock, arguments(round, word, operation: operation), encryption)["p_word"])
    }

    private func state(_ round: Row, viewer: EncryptionIdentity) throws -> Row {
        [
            "couple_id": try #require(viewer.coupleID).uuidString,
            "partner_user_id": try #require(viewer.partnerID).uuidString,
            "current": ["id": UUID().uuidString, "rounds": [round]], "previous": NSNull(),
        ]
    }

    private func firstRound(_ state: Any) throws -> Row {
        let current = try #require((state as? Row)?["current"] as? Row)
        return try #require((current["rounds"] as? [Row])?.first)
    }

    private func check(
        _ pairs: [(String, String)], _ expected: MindMeldWord.Outcome, round: String,
        _ alice: PaeoniaEncryption, _ bob: PaeoniaEncryption
    ) throws {
        for (first, second) in pairs {
            #expect(MindMeldWord.outcome(first, second) == expected, "\(first) / \(second)")
            let mine = try tags(first, round: round, alice), theirs = try tags(second, round: round, bob)
            #expect(serverOutcome(mine, theirs) == expected, "\(first) / \(second)")
            #expect(serverOutcome(theirs, mine) == expected, "\(second) / \(first)")
        }
    }

    @Test func wordRulesMatchTheServerAndTagsScoreTheSameAcrossPhones() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let round = UUID().encryptionID
        for (expected, pairs) in Self.outcomes {
            try check(pairs, expected, round: round, alice, bob)
        }
        // Tags of another round never equal this round's.
        let here = try tags("volcano", round: round, alice)
        let there = try tags("volcano", round: UUID().encryptionID, bob)
        #expect(serverOutcome(here, there) == .miss)
    }

    @Test func aLockInSealsAPaddedWordAndTagsItIdenticallyOnRetry() throws {
        let (alice, _) = try EncryptionFixture.makePair()
        let round = UUID(), operation = UUID()
        let marker = "Fjord-\(Int.random(in: 100...999))"
        let input = arguments(round, "  \(marker)  ", operation: operation)
        let output = try protect(lock, input, alice)
        let wire = try #require(output["p_word"] as? String)
        let text = try json(output)
        #expect(!text.localizedCaseInsensitiveContains(marker))
        #expect(!text.contains(MindMeldWord.matchKey(marker)))
        let tags = try #require(output["p_word_tags"] as? Row)
        for key in ["substitute", "delete"] {
            let list = try #require(tags[key] as? [String])
            #expect(list.count == WordGameProtection.editTagSlots && list == list.sorted())
            #expect(Set(list).count == list.count && list.allSatisfy { $0.count == 32 })
        }
        let binding = ContentBinding(
            "mind_meld_word", object: round.encryptionID, revision: operation.encryptionID, audience: .gated
        )
        let padded = try alice.openText(wire, for: binding)
        #expect(padded.utf8.count == WordGameProtection.sealedWordBytes)
        #expect(WordGameProtection.trimmingPadding(padded) == marker)

        #expect(try json(protect(lock, input, alice)) == text)
        #expect(throws: ContentProtectionError.conflictingRevision) {
            try protect(lock, arguments(round, "pizza", operation: operation), alice)
        }
        for word in ["one two three four", "", "@home", String(repeating: "a", count: 31)] {
            #expect(throws: ContentProtectionError.malformed) { try protect(lock, arguments(round, word), alice) }
        }
    }

    @Test func thePartnerOpensAWordOnlyOnceTheRoundIsRevealedAndOnlyFromThePartner() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let aliceID = try alice.requireIdentity(), bobID = try bob.requireIdentity()
        let round = UUID(), aliceOperation = UUID(), bobOperation = UUID()
        let aliceWire = try sealed(round, "Blåbær", aliceOperation, alice)
        let bobWire = try sealed(round, "blaabaer", bobOperation, bob)
        let revealed: Row = [
            "id": round.uuidString, "state": "revealed", "outcome": "match",
            "my_word": bobWire, "my_word_revision": bobOperation.uuidString,
            "partner_word": aliceWire, "partner_word_revision": aliceOperation.uuidString,
        ]
        let shown = try firstRound(reveal(screen, state(revealed, viewer: bobID), bob))
        #expect(shown["my_word"] as? String == "blaabaer" && shown["partner_word"] as? String == "Blåbær")
        #expect(shown["my_word_revision"] == nil && shown["partner_word_revision"] == nil)

        var open = revealed
        open["state"] = "open"
        open["outcome"] = NSNull()
        #expect(throws: ContentProtectionError.wrongContext) { try reveal(screen, state(open, viewer: bobID), bob) }
        var overclaimed = revealed
        let pizza = UUID()
        overclaimed["my_word"] = try sealed(round, "pizza", pizza, bob)
        overclaimed["my_word_revision"] = pizza.uuidString
        #expect(throws: ContentProtectionError.malformed) { try reveal(screen, state(overclaimed, viewer: bobID), bob) }
        var swapped = revealed
        swapped["partner_word"] = bobWire
        swapped["partner_word_revision"] = bobOperation.uuidString
        #expect(throws: (any Error).self) { try reveal(screen, state(swapped, viewer: bobID), bob) }
        var plaintext = revealed
        plaintext["partner_word"] = "Blåbær"
        plaintext.removeValue(forKey: "partner_word_revision")
        #expect(throws: (any Error).self) { try reveal(screen, state(plaintext, viewer: bobID), bob) }
        var otherRound = revealed
        otherRound["id"] = UUID().uuidString
        #expect(throws: (any Error).self) { try reveal(screen, state(otherRound, viewer: bobID), bob) }
        #expect(throws: ContentProtectionError.wrongContext) {
            try reveal(screen, state(revealed, viewer: aliceID), bob)
        }

        let history: Row = ["games": [["id": UUID().uuidString, "rounds": [revealed.filter { $0.key != "state" }]]]]
        let page = try #require(try reveal("mindMeld:get_mind_meld_history", history, bob) as? Row)
        let games = try #require(page["games"] as? [Row])
        #expect((games.first?["rounds"] as? [Row])?.first?["partner_word"] as? String == "Blåbær")
    }
}

/// Consensio topics, spots, guesses and the keyed spot table.
struct ConsensioProtectionTests {
    private let place = "consensio:place_consensio_spot"
    private let guess = "consensio:guess_consensio_spot"

    /// `spotTableDistance` in `backend/convex/lib/consensio.ts`.
    private func serverDistance(_ table: [String], key: String) -> Int? {
        guard let entry = table.first(where: { $0.prefix(32) == key.prefix(32) }),
              let masked = Int(entry.dropFirst(32), radix: 16),
              let mask = Int(key.dropFirst(32).prefix(2), radix: 16) else { return nil }
        return masked ^ mask
    }

    private func placement(_ round: UUID, operation: UUID, spot: Int, catalog: Bool = false) -> Row {
        var row: Row = [
            "p_round_id": round.uuidString, "p_client_operation_id": operation.uuidString,
            "p_subject": "  Camping ", "p_left_end": "Never again", "p_right_end": "Book it now",
            "p_spot": Double(spot), "p_round_number": 3.0,
        ]
        if catalog {
            row["p_topic_id"] = "camping"
            row["p_topic_language"] = "en"
        }
        return row
    }

    private func guessing(_ round: UUID, _ value: Int, operation: UUID = UUID()) -> Row {
        ["p_round_id": round.uuidString, "p_guess": Double(value), "p_client_operation_id": operation.uuidString]
    }

    private struct Scored {
        let guess: Row
        let operation: UUID
        let distance: Int
    }

    /// A round as the server returns it, waiting for its guess or, with `scored`, guessed.
    private func row(
        _ placed: Row, round: UUID, placer: EncryptionIdentity, operation: UUID, scored: Scored? = nil
    ) throws -> Row {
        var row: Row = [
            "id": round.uuidString, "round_number": 3, "placer_user_id": placer.userID.uuidString,
            "guesser_user_id": try #require(placer.partnerID).uuidString,
            "topic_id": NSNull(), "language": NSNull(), "subject": NSNull(), "left_end": NSNull(),
            "right_end": NSNull(), "spot": NSNull(), "guess": NSNull(), "placed_at": "2026-12-14T12:00:00.000Z",
            "sealed_topic": placed["p_sealed_topic"] ?? NSNull(), "content_revision": operation.uuidString,
            "sealed_spot": NSNull(), "sealed_guess": NSNull(), "guess_revision": NSNull(),
            "distance": NSNull(), "points": NSNull(), "guessed_at": NSNull(), "my_reveal_seen_at": NSNull(),
        ]
        if let scored {
            row["sealed_spot"] = placed["p_sealed_spot"]
            row["sealed_guess"] = scored.guess["p_sealed_guess"]
            row["guess_revision"] = scored.operation.uuidString
            row["distance"] = scored.distance
            row["points"] = ConsensioRules.points(distance: scored.distance)
            row["guessed_at"] = "2026-12-14T12:05:00.000Z"
        }
        return row
    }

    @Test func aPlacementSealsTheTopicAndSpotAndOnlyTheGuessKeyUnlocksTheDistance() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let roundID = UUID(), operation = UUID()
        let placed = try protect(place, placement(roundID, operation: operation, spot: 42), alice)
        let text = try json(placed)
        #expect(!text.contains("Camping") && !text.contains("Never again"))
        for field in ["p_subject", "p_left_end", "p_right_end", "p_spot", "p_topic_id", "p_topic_language"] {
            #expect(placed[field] == nil)
        }
        #expect(placed["p_round_number"] as? Double == 3)
        let table = try #require(placed["p_spot_table"] as? [String])
        #expect(table.count == 101 && table == table.sorted() && table.allSatisfy { $0.count == 34 })
        #expect(try json(protect(place, placement(roundID, operation: operation, spot: 42), alice)) == text)
        let topic = ContentBinding("consensio_topic", object: roundID.encryptionID, revision: operation.encryptionID)
        #expect(try alice.open(#require(placed["p_sealed_topic"] as? String), for: topic).count == 768)

        for value in [0, 41, 42, 50, 100] {
            let guessed = try protect(guess, guessing(roundID, value), bob)
            #expect(guessed["p_guess"] == nil)
            let key = try #require(guessed["p_guess_key"] as? String)
            #expect(serverDistance(table, key: key) == abs(value - 42))
        }
        #expect(throws: ContentProtectionError.malformed) {
            try protect(place, placement(roundID, operation: UUID(), spot: 101), alice)
        }
        var sameEnds = placement(roundID, operation: UUID(), spot: 1)
        sameEnds["p_right_end"] = "NEVER AGAIN"
        #expect(throws: ContentProtectionError.malformed) { try protect(place, sameEnds, alice) }
    }

    @Test func theGuesserReadsTheTopicAtOnceAndTheSpotOnlyWithAMatchingScore() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let placer = try alice.requireIdentity()
        let roundID = UUID(), operation = UUID(), guessOperation = UUID()
        let placed = try protect(place, placement(roundID, operation: operation, spot: 42, catalog: true), alice)
        let waiting = try row(placed, round: roundID, placer: placer, operation: operation)
        let shown = try #require(try reveal(place, waiting, bob) as? Row)
        #expect(shown["subject"] as? String == "Camping" && shown["topic_id"] as? String == "camping")
        #expect(shown["language"] as? String == "en" && shown["spot"] is NSNull)
        #expect(shown["sealed_topic"] == nil && shown["content_revision"] == nil)

        var early = waiting
        early["sealed_spot"] = placed["p_sealed_spot"]
        #expect(throws: ContentProtectionError.wrongContext) { try reveal(place, early, bob) }
        #expect((try reveal(place, early, alice) as? Row)?["spot"] as? Int == 42)

        let guessed = try protect(guess, guessing(roundID, 50, operation: guessOperation), bob)
        let scored = try row(
            placed, round: roundID, placer: placer, operation: operation,
            scored: Scored(guess: guessed, operation: guessOperation, distance: 8)
        )
        for reader in [alice, bob] {
            let row = try #require(try reveal(guess, scored, reader) as? Row)
            #expect(row["spot"] as? Int == 42 && row["guess"] as? Int == 50 && row["distance"] as? Int == 8)
        }
        var tampered = scored
        tampered["distance"] = 2
        #expect(throws: ContentProtectionError.malformed) { try reveal(guess, tampered, bob) }
        var legacy = waiting
        legacy.removeValue(forKey: "sealed_topic")
        legacy["subject"] = "Camping"
        #expect(throws: ContentProtectionError.malformed) { try reveal(place, legacy, bob) }

        let state: Row = [
            "couple_id": try #require(placer.coupleID).uuidString, "partner_user_id": placer.userID.uuidString,
            "game": NSNull(), "current_round": scored, "previous_round": NSNull(),
        ]
        let read = try #require(try reveal("consensio:get_consensio", state, bob) as? Row)
        #expect((read["current_round"] as? Row)?["guess"] as? Int == 50)
        let chat: Row = ["kind": "consensio", "result": scored]
        let conversation = try #require(try reveal("gameConversations:get_game_conversation", chat, bob) as? Row)
        #expect((conversation["result"] as? Row)?["subject"] as? String == "Camping")
    }
}
