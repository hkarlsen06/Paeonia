import Foundation

/// Guess my spot: the sender seals the spot, place and date; the guesser seals the pin. The server
/// hands the spot envelope to the guesser only after the guess, and this phone reports the distance.
nonisolated extension SecretGameProtection {
    static let guessMySpotPaths: Set<String> = [
        "guessMySpot:get_guess_my_spot", "guessMySpot:get_guess_my_spot_history",
        "guessMySpot:send_guess_my_spot_photo", "guessMySpot:submit_guess_my_spot_guess",
        "guessMySpot:score_guess_my_spot_round"
    ]

    static let spotBytes = 1_024
    static let pinBytes = 64
    private static let spotFields = [
        "spot_latitude", "spot_longitude", "place_name", "place_city", "place_country_code", "taken_on"
    ]

    static func guessMySpot(path: String, _ raw: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        switch path {
        case "guessMySpot:get_guess_my_spot":
            var state = try row(raw)
            let (me, partner) = try members(encryption)
            let listedPartner = try absent(state["partner_user_id"]) ? partner : id(state["partner_user_id"])
            guard try id(state["user_id"]) == me, listedPartner == partner else {
                throw ContentProtectionError.wrongContext
            }
            if let couple = state["couple_id"], try id(couple) != encryption.requireIdentity().coupleID {
                throw ContentProtectionError.wrongContext
            }
            state["current_round"] = try round(state["current_round"], encryption)
            state["previous_round"] = try round(state["previous_round"], encryption)
            return state
        case "guessMySpot:get_guess_my_spot_history":
            var history = try row(raw)
            guard let rounds = history["rounds"] as? [Row] else { throw ContentProtectionError.malformed }
            history["rounds"] = try rounds.compactMap { try round($0, encryption) as? Row }
            return history
        default:
            return try round(raw, encryption, receipt: true)
        }
    }

    private static func spotBinding(_ round: UUID, _ revision: UUID) -> ContentBinding {
        ContentBinding("guess_spot", object: round.encryptionID, revision: revision.encryptionID, audience: .gated)
    }

    private static func pinBinding(_ round: UUID, _ revision: UUID) -> ContentBinding {
        ContentBinding("guess_spot_guess", object: round.encryptionID, revision: revision.encryptionID)
    }

    // MARK: Writes

    static func protectSpot(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        _ = try members(encryption)
        let round = try id(args["p_round_id"])
        let operation = try id(args["p_client_operation_id"])
        var fields = try coordinate(args, prefix: "p_")
        fields["place_name"] = try place(args["p_place_name"], max: 120)
        fields["place_city"] = try place(args["p_place_city"], max: 80)
        fields["place_country_code"] = try country(args["p_place_country_code"])
        fields["taken_on"] = try day(args["p_taken_on"])
        args["p_sealed_spot"] = try encryption.seal(json(fields, bytes: spotBytes), for: spotBinding(round, operation))
        for name in spotFields.map({ "p_" + $0 }) + ["p_latitude", "p_longitude"] { args.removeValue(forKey: name) }
    }

    static func protectGuess(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        _ = try members(encryption)
        let round = try id(args["p_round_id"])
        let operation = try id(args["p_client_operation_id"])
        let fields = try coordinate(args, prefix: "p_")
        args["p_sealed_guess"] = try encryption.seal(json(fields, bytes: pinBytes), for: pinBinding(round, operation))
        args.removeValue(forKey: "p_latitude")
        args.removeValue(forKey: "p_longitude")
    }

    /// The coordinate rounded to 6 decimals, as the server stored legacy ones.
    private static func coordinate(_ values: Row, prefix: String) throws -> Row {
        func degrees(_ name: String, _ limit: Double) throws -> Double {
            guard let numeric = values[prefix + name] as? NSNumber, CFGetTypeID(numeric) != CFBooleanGetTypeID(),
                  numeric.doubleValue.isFinite, abs(numeric.doubleValue) <= limit else {
                throw ContentProtectionError.malformed
            }
            return (numeric.doubleValue * 1e6).rounded() / 1e6
        }
        return ["latitude": try degrees("latitude", 90), "longitude": try degrees("longitude", 180)]
    }

    /// Trimmed with each run of whitespace as one space, as the server normalized legacy names.
    private static func place(_ raw: Any?, max: Int) throws -> Any {
        guard !absent(raw) else { return NSNull() }
        guard let text = raw as? String else { throw ContentProtectionError.malformed }
        let name = text.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        guard !name.isEmpty else { return NSNull() }
        let hidden: Set<Unicode.GeneralCategory> = [.control, .privateUse, .unassigned]
        guard name.unicodeScalars.count <= max,
              !name.unicodeScalars.contains(where: { hidden.contains($0.properties.generalCategory) })
        else { throw ContentProtectionError.malformed }
        return name
    }

    private static func country(_ raw: Any?) throws -> Any {
        guard !absent(raw), let text = raw as? String, !text.isEmpty else { return NSNull() }
        guard text.utf8.count == 2, text.utf8.allSatisfy({ (65...90).contains($0) }) else {
            throw ContentProtectionError.malformed
        }
        return text
    }

    private static func day(_ raw: Any?) throws -> Any {
        guard !absent(raw) else { return NSNull() }
        guard let text = raw as? String, text.utf8.count == 10,
              (try? Date(text + "T00:00:00Z", strategy: .iso8601)) != nil else {
            throw ContentProtectionError.malformed
        }
        return text
    }

    private static func json(_ fields: Row, bytes: Int) throws -> Data {
        let data = try JSONSerialization.data(withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
        return try padded(data, bytes: bytes)
    }

    // MARK: Reads

    /// Opens a round into the legacy fields. `score_pending` marks a guessed round the server has not
    /// scored yet, so the gateway reports the distance this phone can now measure.
    static func round(_ raw: Any?, _ encryption: PaeoniaEncryption, receipt: Bool = false) throws -> Any {
        guard let raw, !(raw is NSNull) else { return NSNull() }
        var round = try row(raw)
        let (me, partner) = try members(encryption)
        let roundID = try id(round["id"])
        let sender = try id(round["sender_user_id"])
        let guesser = try id(round["guesser_user_id"])
        guard Set([sender, guesser]) == Set([me, partner]) else { throw ContentProtectionError.wrongContext }
        if try WithheldGame(round, encryption, keeping: [
            "round_number", "sender_user_id", "guesser_user_id", "sent_at", "distance_m", "points", "guessed_at",
            "my_reveal_seen_at", "can_delete",
        ], clearing: [
            "photo_media_asset_id", "photo_width", "photo_height", "photo_accessibility_text", "spot_latitude",
            "spot_longitude", "place_name", "place_city", "place_country_code", "taken_on", "guess_latitude",
            "guess_longitude",
        ]) != nil {
            guard !receipt, round["guessed_at"] is String else { throw ContentProtectionError.wrongContext }
            return NSNull()
        }
        let guessed = try verifyRelease(round, isSender: sender == me)
        let read = GameHistoryRead(encryption)
        try openSpot(&round, id: roundID, sender: sender, read)
        try openGuess(&round, id: roundID, guesser: guesser, read)
        if !absent(round["photo_accessibility_text"]) {
            guard let wire = round["photo_accessibility_text"] as? String else {
                throw ContentProtectionError.malformed
            }
            round["photo_accessibility_text"] = try read.description(wire, object: roundID, author: sender)
        }
        return try read.result(round, finished: guessed && !receipt) ?? NSNull()
    }

    private static func verifyRelease(_ row: Row, isSender: Bool) throws -> Bool {
        let guessed = row["sealed_guess"] is String
        let legacy = spotFields + ["guess_latitude", "guess_longitude", "score_pending"]
        guard legacy.allSatisfy({ absent(row[$0]) }),
              row["guessed_at"] == nil || guessed == (row["guessed_at"] is String) else {
            throw ContentProtectionError.malformed
        }
        guard (isSender || guessed) == (row["sealed_spot"] is String) else {
            throw ContentProtectionError.wrongContext
        }
        return guessed
    }

    private static func openSpot(
        _ round: inout Row, id roundID: UUID, sender: UUID, _ read: GameHistoryRead
    ) throws {
        let sealed = round.removeValue(forKey: "sealed_spot")
        let revision = round.removeValue(forKey: "spot_revision")
        guard let wire = sealed as? String else {
            guard absent(sealed), absent(revision) else { throw ContentProtectionError.malformed }
            return
        }
        let binding = try spotBinding(roundID, id(revision))
        guard let fields = try open(wire, binding, sender, spotBytes, read) else { return }
        let point = try coordinate(fields, prefix: "")
        round["spot_latitude"] = point["latitude"]
        round["spot_longitude"] = point["longitude"]
        round["place_name"] = try place(fields["place_name"], max: 120)
        round["place_city"] = try place(fields["place_city"], max: 80)
        round["place_country_code"] = try country(fields["place_country_code"])
        round["taken_on"] = try day(fields["taken_on"])
    }

    private static func openGuess(
        _ round: inout Row, id roundID: UUID, guesser: UUID, _ read: GameHistoryRead
    ) throws {
        let sealed = round.removeValue(forKey: "sealed_guess")
        let revision = round.removeValue(forKey: "guess_revision")
        guard let wire = sealed as? String else {
            guard absent(sealed), absent(revision) else { throw ContentProtectionError.malformed }
            return
        }
        let binding = try pinBinding(roundID, id(revision))
        guard let pin = try open(wire, binding, guesser, pinBytes, read) else { return }
        let point = try coordinate(pin, prefix: "")
        round["guess_latitude"] = point["latitude"]
        round["guess_longitude"] = point["longitude"]
        if absent(round["distance_m"]), !absent(round["spot_latitude"]) { round["score_pending"] = true }
    }

    private static func open(
        _ wire: String, _ binding: ContentBinding, _ author: UUID, _ bytes: Int, _ read: GameHistoryRead
    ) throws -> Row? {
        guard wire.utf8.count < 4_096 else { throw ContentProtectionError.malformed }
        guard let content = try read.open(wire, for: binding, author: author) else { return nil }
        guard content.count == bytes else { throw ContentProtectionError.malformed }
        return try row(JSONSerialization.jsonObject(with: content))
    }
}
