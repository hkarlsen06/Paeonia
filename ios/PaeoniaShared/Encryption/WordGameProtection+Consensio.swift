import Foundation

/// Consensio: the topic is shared once placed, the spot reaches the guesser
/// only after the guess, and the server scores the guess from a table of keyed
/// codes, one for every possible guess, so it learns the distance and nothing else.
nonisolated extension WordGameProtection {
    /// The server's `SEALED_TOPIC_BYTES`. Catalog and own topics pad to the same size.
    static let sealedTopicBytes = 768
    private static let plainPlacementFields = [
        "p_topic_id", "p_topic_language", "p_subject", "p_left_end", "p_right_end", "p_spot",
    ]

    static func placeSpot(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        let round = try id(args["p_round_id"]).encryptionID
        let revision = try id(args["p_client_operation_id"]).encryptionID
        let spot = try spotValue(args["p_spot"])
        var topic = try [
            "subject": text(args["p_subject"]),
            "left_end": text(args["p_left_end"]),
            "right_end": text(args["p_right_end"]),
        ]
        guard ConsensioRules.ownTopicIssue(
            subject: topic["subject"] ?? "", leftEnd: topic["left_end"] ?? "", rightEnd: topic["right_end"] ?? ""
        ) == nil else { throw ContentProtectionError.malformed }
        if let topicID = args["p_topic_id"] as? String {
            guard let language = args["p_topic_language"] as? String, !topicID.isEmpty else {
                throw ContentProtectionError.malformed
            }
            topic["topic_id"] = topicID
            topic["language"] = language
        }
        let json = try JSONSerialization.data(withJSONObject: topic, options: [.sortedKeys, .withoutEscapingSlashes])
        guard json.count <= sealedTopicBytes else { throw ContentProtectionError.malformed }
        let padded = json + Data(repeating: 0x20, count: sealedTopicBytes - json.count)
        for field in plainPlacementFields {
            args.removeValue(forKey: field)
        }
        args["p_sealed_topic"] = try encryption.seal(
            padded, for: ContentBinding("consensio_topic", object: round, revision: revision)
        )
        args["p_sealed_spot"] = try encryption.sealText(
            digits(spot), for: ContentBinding("consensio_spot", object: round, revision: revision, audience: .gated)
        )
        args["p_spot_table"] = try spotTable(spot: spot, round: round) {
            try encryption.authenticationCode(Data($0.utf8), domain: $1)
        }
    }

    static func guessSpot(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        let round = try id(args["p_round_id"]).encryptionID
        let revision = try id(args["p_client_operation_id"]).encryptionID
        guard let guess = try args.removeValue(forKey: "p_guess").map(spotValue) else {
            throw ContentProtectionError.malformed
        }
        args["p_sealed_guess"] = try encryption.sealText(
            digits(guess), for: ContentBinding("consensio_guess", object: round, revision: revision)
        )
        args["p_guess_key"] = try encryption.authenticationCode(Data(digits(guess).utf8), domain: spotDomain(round))
    }

    /// For every guess g from 0 to 100: the first 32 hex characters of its
    /// keyed code K(g), then |g - spot| XOR the next byte of K(g). Sorted by
    /// tag, so the order says nothing. The guesser sends K(guess) to unlock one entry.
    static func spotTable(
        spot: Int, round: String, mac: (_ data: String, _ domain: String) throws -> String
    ) throws -> [String] {
        try (0...ConsensioRules.maxSpot).map { guess in
            let code = try mac(digits(guess), spotDomain(round))
            guard code.count == 64, let mask = UInt8(code.dropFirst(32).prefix(2), radix: 16) else {
                throw ContentProtectionError.malformed
            }
            return String(code.prefix(32)) + String(format: "%02x", UInt8(abs(guess - spot)) ^ mask)
        }.sorted()
    }

    private static func spotDomain(_ round: String) -> String {
        "consensio.\(round).spot"
    }

    private static func digits(_ value: Int) -> String {
        String(format: "%03d", value)
    }

    private static func spotValue(_ value: Any?) throws -> Int {
        let spot = try whole(value)
        guard (0...ConsensioRules.maxSpot).contains(spot) else { throw ContentProtectionError.malformed }
        return spot
    }

    private static func text(_ value: Any?) throws -> String {
        guard let text = value as? String else { throw ContentProtectionError.malformed }
        return ConsensioRules.normalized(text)
    }
}

nonisolated extension WordGameProtection.Reader {
    typealias Row = WordGameProtection.Row

    /// A round of any Consensio read or receipt. The topic comes from the placer,
    /// the spot from the placer only once guessed for the guesser, and the guess
    /// from the guesser. The server's distance and points must match them.
    func consensioRound(_ value: Any?) throws -> Row? {
        let legacy = ["topic_id", "language", "subject", "left_end", "right_end", "spot", "guess"]
        guard var row = value as? Row, legacy.allSatisfy({ row[$0] is NSNull }) else {
            throw ContentProtectionError.malformed
        }
        let round = try WordGameProtection.id(row["id"]).encryptionID
        let placer = try WordGameProtection.id(row["placer_user_id"])
        let guesser = try WordGameProtection.id(row["guesser_user_id"])
        guard Set([placer, guesser]) == Set([me, partner]) else { throw ContentProtectionError.wrongContext }
        if try WithheldGame(row, read.encryption, keeping: [
            "round_number", "placer_user_id", "guesser_user_id", "placed_at", "distance", "points", "guessed_at",
            "my_reveal_seen_at",
        ], clearing: Set(legacy)) != nil {
            guard row["guessed_at"] is String else { throw ContentProtectionError.wrongContext }
            return nil
        }
        guard row["sealed_topic"] is String else { throw ContentProtectionError.malformed }
        let revision = try WordGameProtection.id(row.removeValue(forKey: "content_revision")).encryptionID
        let guessed = row["guessed_at"] is String
        guard guessed == (row["sealed_guess"] is String), guessed == (row["guess_revision"] is String),
              (!guessed && me == guesser) || row["sealed_spot"] is String else {
            throw ContentProtectionError.malformed
        }
        if row["sealed_spot"] is String, !guessed, me == guesser { throw ContentProtectionError.wrongContext }

        let topic = try topic(row.removeValue(forKey: "sealed_topic"), round: round, revision: revision, placer: placer)
        row.merge(topic) { $1 }
        let spotBinding = ContentBinding("consensio_spot", object: round, revision: revision, audience: .gated)
        let spot = try number(row.removeValue(forKey: "sealed_spot"), spotBinding, author: placer)
        let guess = try guess(row, round: round, guesser: guesser)
        row.removeValue(forKey: "sealed_guess")
        row.removeValue(forKey: "guess_revision")
        if guessed { try checkScore(row, guess: guess, spot: spot) }
        row["spot"] = spot ?? NSNull()
        row["guess"] = guess ?? NSNull()
        return row
    }

    private func guess(_ row: Row, round: String, guesser: UUID) throws -> Int? {
        guard let sealed = row["sealed_guess"], !(sealed is NSNull) else { return nil }
        let revision = try WordGameProtection.id(row["guess_revision"]).encryptionID
        return try number(sealed, ContentBinding("consensio_guess", object: round, revision: revision), author: guesser)
    }

    private func checkScore(_ row: Row, guess: Int?, spot: Int?) throws {
        let distance = try WordGameProtection.whole(row["distance"])
        if let guess, let spot, distance != abs(guess - spot) { throw ContentProtectionError.malformed }
        guard (0...ConsensioRules.maxSpot).contains(distance),
              try WordGameProtection.whole(row["points"]) == ConsensioRules.points(distance: distance) else {
            throw ContentProtectionError.malformed
        }
    }

    private func topic(_ value: Any?, round: String, revision: String, placer: UUID) throws -> [String: Any] {
        guard let wire = value as? String else { throw ContentProtectionError.malformed }
        let binding = ContentBinding("consensio_topic", object: round, revision: revision)
        guard let padded = try read.open(wire, for: binding, author: placer) else { return [:] }
        guard padded.count == WordGameProtection.sealedTopicBytes,
              let text = String(data: padded, encoding: .utf8),
              let topic = try JSONSerialization.jsonObject(
                  with: Data(WordGameProtection.trimmingPadding(text).utf8)
              ) as? [String: String],
              Set(topic.keys).isSubset(of: ["topic_id", "language", "subject", "left_end", "right_end"]),
              let subject = topic["subject"], let left = topic["left_end"], let right = topic["right_end"],
              (topic["topic_id"] == nil) == (topic["language"] == nil),
              ConsensioRules.ownTopicIssue(subject: subject, leftEnd: left, rightEnd: right) == nil,
              ConsensioRules.normalized(subject) == subject, ConsensioRules.normalized(left) == left,
              ConsensioRules.normalized(right) == right else {
            throw ContentProtectionError.malformed
        }
        return [
            "topic_id": topic["topic_id"] ?? NSNull(), "language": topic["language"] ?? NSNull(),
            "subject": subject, "left_end": left, "right_end": right,
        ]
    }

    private func number(_ value: Any?, _ binding: ContentBinding, author: UUID) throws -> Int? {
        guard let wire = value as? String else {
            guard value == nil || value is NSNull else { throw ContentProtectionError.malformed }
            return nil
        }
        guard let text = try read.text(wire, for: binding, author: author) else { return nil }
        guard text.utf8.count == 3, text.utf8.allSatisfy({ (48...57).contains($0) }), let number = Int(text),
              (0...ConsensioRules.maxSpot).contains(number) else {
            throw ContentProtectionError.malformed
        }
        return number
    }
}
