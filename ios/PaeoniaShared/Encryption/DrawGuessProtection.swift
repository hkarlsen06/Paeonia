import Foundation

/// Draw & Guess words and guesses travel only as `p1` envelopes. The server decides a guess by
/// comparing two keyed codes, and the drawer's phone picks the three choices
/// (`DrawGuessProtection+Words.swift`). The server side is `backend/convex/drawAndGuess.ts`.
nonisolated enum DrawGuessProtection {
    typealias Row = [String: Any]

    private enum Route: String {
        case state = "drawAndGuess:get_draw_and_guess"
        case pick = "drawAndGuess:pick_draw_word"
        case guess = "drawAndGuess:submit_guess"
        case history = "drawAndGuess:get_draw_and_guess_history"
        case historyRound = "drawAndGuess:get_draw_and_guess_history_round"
        case records = "drawAndGuess:get_draw_and_guess_records"
        case favorites = "favorites:get_favorite_summaries"
    }

    static let wordKind = "draw_guess_word"
    static let guessKind = "draw_guess_guess"
    static let historyKind = "draw_guess_history"
    static let answerDomain = "draw_guess_answer"
    /// `SEALED_TEXT_BYTES` in `backend/convex/lib/drawAndGuess.ts`: every word and guess is padded
    /// with spaces to this many UTF-8 bytes, so the envelope's length says nothing about the word.
    static let sealedTextBytes = 160
    /// `MAX_GUESS_LENGTH` in the backend.
    static let maxAnswerLength = 40

    static func handles(_ path: String) -> Bool {
        Route(rawValue: path) != nil
    }

    static func protect(path: String, arguments: inout Row, encryption: PaeoniaEncryption) throws {
        switch try route(path) {
        case .pick: try protectPick(&arguments, encryption)
        case .guess: try protectGuess(&arguments, encryption)
        default: break
        }
    }

    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        let route = try route(path)
        if value is NSNull { return }
        switch route {
        case .state:
            value = try state(row(value), encryption)
        case .pick:
            value = try picked(row(value), encryption)
        case .history:
            var page = try row(value)
            page["rounds"] = try rows(page["rounds"]).compactMap { try revealHistoryRound($0, encryption: encryption) }
            value = page
        case .historyRound:
            value = try revealHistoryRound(row(value), encryption: encryption) ?? NSNull()
        case .records:
            var records = try row(value)
            records["partners"] = try rows(records["partners"]).map { try partnerRecords($0, encryption) }
            value = records
        case .favorites:
            value = try rows(value).map { try favorite($0, encryption) }
        case .guess:
            break
        }
    }

    private static func route(_ path: String) throws -> Route {
        guard let route = Route(rawValue: path) else { throw ContentProtectionError.wrongContext }
        return route
    }

    // MARK: - Shared with other transforms

    /// Opens a round's word for the round and its drawer. The game chat and favorites use it too.
    static func openWord(_ wire: Any?, roundID: UUID, drawer: UUID, encryption: PaeoniaEncryption) throws -> String {
        let read = GameHistoryRead(encryption)
        guard let word = try openWord(wire, roundID: roundID, drawer: drawer, read) else {
            throw ContentProtectionError.missingKey
        }
        return word
    }

    private static func openWord(
        _ wire: Any?, roundID: UUID, drawer: UUID, _ read: GameHistoryRead
    ) throws -> String? {
        let binding = ContentBinding(wordKind, object: roundID.encryptionID, revision: roundID.encryptionID)
        return try openAnswer(wire, binding: binding, author: drawer, read)
    }

    /// One `get_draw_and_guess_history_round` row, also inside `gameConversations:get_game_conversation`:
    /// the word, every guess and the drawing description.
    static func revealHistoryRound(_ row: Row, encryption: PaeoniaEncryption) throws -> Row? {
        let read = GameHistoryRead(encryption)
        let roundID = try id(row["id"])
        let (drawer, guesser) = try players(row, encryption)
        if try withheld(row, list: "guesses", encryption) { return nil }
        guard row["word"] is NSNull, let guesses = row["guesses"] as? [Any], guesses.isEmpty else {
            throw ContentProtectionError.wrongContext
        }
        var output = row
        output["word"] = try openWord(output.removeValue(forKey: "sealed_word"), roundID: roundID, drawer: drawer, read)
        output["guesses"] = try rows(output.removeValue(forKey: "sealed_guesses")).compactMap { guess in
            guard guess["legacy_withheld"] == nil, guess["text"] is NSNull else {
                throw ContentProtectionError.wrongContext
            }
            return try openGuess(guess["sealed_text"], roundID: roundID, guessID: id(guess["id"]), guesser: guesser,
                                 read)
        }
        output["drawing_accessibility_text"] = try description(row["drawing_accessibility_text"], roundID: roundID,
                                                               drawer: drawer, read)
        return try read.result(output)
    }

    /// The text both phones code and compare: composed, single spaces, lowercase.
    static func answer(_ text: String) -> String {
        text.precomposedStringWithCanonicalMapping
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .lowercased()
    }

    /// The keyed code of an answer in one round. Only the pair can make it, and it never repeats
    /// across rounds, so the server can match a guess without learning or comparing words.
    static func answerTag(_ text: String, roundID: UUID, encryption: PaeoniaEncryption) throws -> String {
        try encryption.authenticationCode(Data("\(roundID.encryptionID)\n\(answer(text))".utf8), domain: answerDomain)
    }

    // MARK: - Writes

    /// `p_word` is the word the drawer picked, `p_word_history` their next history. Both leave the
    /// phone sealed. The tag lets the server match the guess that names the word.
    private static func protectPick(_ arguments: inout Row, _ encryption: PaeoniaEncryption) throws {
        let gameID = try id(arguments["p_game_id"])
        let roundID = try id(arguments["p_round_id"])
        for field in ["p_custom_word", "p_word_id", "p_sealed_word", "p_word_tag", "p_sealed_word_history"]
            where !(arguments[field] == nil || arguments[field] is NSNull) {
            throw ContentProtectionError.wrongContext
        }
        let word = try validAnswer(arguments.removeValue(forKey: "p_word"))
        let binding = ContentBinding(wordKind, object: roundID.encryptionID, revision: roundID.encryptionID)
        arguments["p_sealed_word"] = try encryption.sealText(padded(word), for: binding)
        arguments["p_word_tag"] = try answerTag(word, roundID: roundID, encryption: encryption)
        if let history = arguments.removeValue(forKey: "p_word_history"), !(history is NSNull) {
            let words = try DrawAndGuessWordHistory(json: row(history))
            arguments["p_sealed_word_history"] = try encryption.seal(
                words.encoded(), for: historyBinding(gameID: gameID, revision: roundID)
            )
        }
    }

    /// A guess is its own envelope and code. The client operation id is its id, so a retry seals
    /// the same bytes.
    private static func protectGuess(_ arguments: inout Row, _ encryption: PaeoniaEncryption) throws {
        let roundID = try id(arguments["p_round_id"])
        let guessID = try id(arguments["p_client_operation_id"])
        for field in ["p_guess_id", "p_sealed_guess", "p_guess_tag"]
            where !(arguments[field] == nil || arguments[field] is NSNull) {
            throw ContentProtectionError.wrongContext
        }
        let guess = try validAnswer(arguments.removeValue(forKey: "p_guess"))
        let binding = ContentBinding(guessKind, object: roundID.encryptionID, revision: guessID.encryptionID)
        arguments["p_guess_id"] = guessID.encryptionID
        arguments["p_sealed_guess"] = try encryption.sealText(padded(guess), for: binding)
        arguments["p_guess_tag"] = try answerTag(guess, roundID: roundID, encryption: encryption)
    }
}

// MARK: - Reads

nonisolated extension DrawGuessProtection {
    private static func players(_ row: Row, _ encryption: PaeoniaEncryption) throws -> (UUID, UUID) {
        let identity = try encryption.requireIdentity()
        guard let partner = identity.partnerID else { throw ContentProtectionError.unverified }
        let drawer = try id(row["drawer_user_id"])
        let guesser = try id(row["guesser_user_id"])
        guard Set([drawer, guesser]) == Set([identity.userID, partner]) else {
            throw ContentProtectionError.wrongContext
        }
        return (drawer, guesser)
    }

    private static func state(_ value: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        try verifyViewer(value, encryption)
        var state = value
        var words: [String] = []
        if let current = state["current_round"], !(current is NSNull) {
            let round = try round(row(current), encryption)
            if let round { words.append(try text(round["word"])) }
            state["current_round"] = round ?? NSNull()
        }
        let recent = try rows(state["recent_rounds"]).compactMap { try round($0, encryption) }
        words += try recent.map { try text($0["word"]) }
        state["recent_rounds"] = recent

        let offer = state.removeValue(forKey: "word_offer")
        // Choices from the server belong to legacy accounts. Picking one would tell it the word.
        guard state["choices"] == nil || state["choices"] is NSNull else { throw ContentProtectionError.wrongContext }
        guard let offer, !(offer is NSNull) else { return state }
        let picks = try offering(row(offer), state: state, recentWords: words, encryption)
        state["choices"] = picks.choices
        state["next_word_history"] = try JSONSerialization.jsonObject(with: picks.next.encoded())
        return state
    }

    private static func verifyViewer(_ state: Row, _ encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        guard try id(state["user_id"]) == identity.userID else { throw ContentProtectionError.wrongContext }
        if let couple = state["couple_id"], try id(couple) != identity.coupleID {
            throw ContentProtectionError.wrongContext
        }
        if let partner = state["partner_user_id"], !(partner is NSNull), try id(partner) != identity.partnerID {
            throw ContentProtectionError.wrongContext
        }
    }

    private static func offering(
        _ offer: Row, state: Row, recentWords: [String], _ encryption: PaeoniaEncryption
    ) throws -> DrawGuessWords.Offer {
        let me = try id(state["user_id"])
        let game = try row(state["game"])
        let gameID = try id(game["id"])
        let turn = try number(game["turn_number"])
        guard try id(offer["game_id"]) == gameID, try number(offer["turn_number"]) == turn,
              try id(game["turn_user_id"]) == me, game["state"] as? String == "choosing_word",
              let language = try row(state["settings"])["language"] as? String
        else { throw ContentProtectionError.wrongContext }
        var history = DrawAndGuessWordHistory()
        if let stored = offer["history"], !(stored is NSNull) {
            let entry = try row(stored)
            let revision = try id(entry["revision"])
            let data = try encryption.open(
                text(entry["sealed"], limit: 120_000),
                for: historyBinding(gameID: gameID, revision: revision), author: me
            )
            history = try DrawAndGuessWordHistory(data: data)
        }
        return try DrawGuessWords.offer(
            .init(user: me, game: gameID, number: turn, language: language),
            history: history, recentWords: recentWords, encryption: encryption
        )
    }

    private static func round(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row? {
        let read = GameHistoryRead(encryption)
        let roundID = try id(row["id"])
        let (drawer, guesser) = try players(row, encryption)
        if try withheld(row, list: "attempts", encryption) { return nil }
        guard row["word"] is NSNull else { throw ContentProtectionError.wrongContext }
        var output = row
        output["word"] = try openWord(output.removeValue(forKey: "sealed_word"), roundID: roundID, drawer: drawer, read)
        output["attempts"] = try rows(row["attempts"]).map { attempt in
            guard attempt["legacy_withheld"] == nil, attempt["text"] is NSNull,
                  try id(attempt["user_id"]) == guesser else {
                throw ContentProtectionError.wrongContext
            }
            var opened = attempt
            opened["text"] = try openGuess(opened.removeValue(forKey: "sealed_text"), roundID: roundID,
                                           guessID: id(attempt["id"]), guesser: guesser, read)
            return opened
        }
        output["drawing_accessibility_text"] = try description(row["drawing_accessibility_text"], roundID: roundID,
                                                               drawer: drawer, read)
        let finished = ["solved", "missed"].contains(row["state"] as? String ?? "")
        return try read.result(output, finished: finished)
    }

    private static func withheld(_ row: Row, list: String, _ encryption: PaeoniaEncryption) throws -> Bool {
        guard try WithheldGame(row, encryption, keeping: [
            "drawer_user_id", "guesser_user_id", "round_number", "state", "difficulty", "points", "attempt_count",
            "solve_ms", "speed_bonus", "first_try_bonus", "hints_used", "personal_best", "started_at", "ended_at",
            "drawing_submitted_at", "guesser_first_seen_at", "drawer_result_seen_at", "guesser_result_seen_at", list,
        ], clearing: ["word", "drawing_media_asset_id", "drawing_accessibility_text"]) != nil else { return false }
        guard ["solved", "missed"].contains(row["state"] as? String ?? ""), row["word"] is NSNull,
              (row[list] as? [Any])?.isEmpty == true else { throw ContentProtectionError.wrongContext }
        return true
    }

    private static func picked(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        guard row["legacy_withheld"] == nil, row["word"] is NSNull else { throw ContentProtectionError.wrongContext }
        var output = row
        output["word"] = try openWord(output.removeValue(forKey: "sealed_word"), roundID: id(row["round_id"]),
                                      drawer: encryption.requireIdentity().userID, encryption: encryption)
        return output
    }

    private static func partnerRecords(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        guard row["legacy_withheld"] == nil, row["fastest_solve_word"] is NSNull else {
            throw ContentProtectionError.wrongContext
        }
        var output = row
        guard let sealed = output.removeValue(forKey: "fastest_solve_sealed_word"), !(sealed is NSNull) else {
            return output
        }
        let fastest = try self.row(sealed)
        output["fastest_solve_word"] = try openWord(
            fastest["sealed_word"], roundID: id(fastest["round_id"]), drawer: id(fastest["drawer_user_id"]),
            GameHistoryRead(encryption)
        ) ?? NSNull()
        return output
    }

    /// Only Draw & Guess rounds. Other favorites belong to their own transforms.
    private static func favorite(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        guard row["kind"] as? String == "game_round" else { return row }
        var summary = try self.row(row["summary"])
        if let hidden = try WithheldGame.favorite(row, summary: summary, encryption) { return hidden }
        guard summary["title"] is NSNull, summary["unreadable"] == nil else {
            throw ContentProtectionError.wrongContext
        }
        guard let sealed = summary.removeValue(forKey: "sealed_title") else { throw ContentProtectionError.malformed }
        let roundID = try id(summary.removeValue(forKey: "title_round_id"))
        guard roundID == (try id(row["target_id"])) else { throw ContentProtectionError.wrongContext }
        let drawer = try id(summary.removeValue(forKey: "title_author"))
        if let revision = summary.removeValue(forKey: "title_revision"), try id(revision) != roundID {
            throw ContentProtectionError.wrongContext
        }
        let title = try openWord(sealed, roundID: roundID, drawer: drawer, GameHistoryRead(encryption))
        summary["title"] = title ?? NSNull()
        summary["unreadable"] = title == nil
        var output = row
        output["summary"] = summary
        return output
    }

    // MARK: - Opening

    private static func openGuess(
        _ wire: Any?, roundID: UUID, guessID: UUID, guesser: UUID, _ read: GameHistoryRead
    ) throws -> String? {
        let binding = ContentBinding(guessKind, object: roundID.encryptionID, revision: guessID.encryptionID)
        return try openAnswer(wire, binding: binding, author: guesser, read)
    }

    /// Opens a padded word or guess. The padding must be exact and the text already in the form
    /// `answer(_:)` makes, so the server can't swap in a differently written look-alike.
    private static func openAnswer(
        _ wire: Any?, binding: ContentBinding, author: UUID, _ read: GameHistoryRead
    ) throws -> String? {
        guard let text = try read.text(text(wire, limit: 4_000), for: binding, author: author) else { return nil }
        guard text.utf8.count == sealedTextBytes else { throw ContentProtectionError.malformed }
        let trimmed = String(text.reversed().drop { $0 == " " }.reversed())
        guard answer(trimmed) == trimmed, (1...maxAnswerLength).contains(trimmed.count) else {
            throw ContentProtectionError.malformed
        }
        return trimmed
    }

    private static func description(
        _ value: Any?, roundID: UUID, drawer: UUID, _ read: GameHistoryRead
    ) throws -> Any {
        guard let value, !(value is NSNull) else { return NSNull() }
        guard let wire = value as? String else { throw ContentProtectionError.malformed }
        return try read.description(wire, object: roundID, author: drawer) ?? NSNull()
    }

    // MARK: - Helpers

    static func historyBinding(gameID: UUID, revision: UUID) -> ContentBinding {
        ContentBinding(historyKind, object: gameID.encryptionID, revision: revision.encryptionID, audience: .personal)
    }

    private static func validAnswer(_ value: Any?) throws -> String {
        guard let raw = value as? String else { throw ContentProtectionError.malformed }
        let text = answer(raw)
        guard (1...maxAnswerLength).contains(text.count) else { throw ContentProtectionError.malformed }
        return text
    }

    private static func padded(_ text: String) throws -> String {
        let length = text.utf8.count
        guard length <= sealedTextBytes else { throw ContentProtectionError.malformed }
        return text + String(repeating: " ", count: sealedTextBytes - length)
    }

    private static func row(_ value: Any?) throws -> Row {
        guard let row = value as? Row else { throw ContentProtectionError.malformed }
        return row
    }

    private static func rows(_ value: Any?) throws -> [Row] {
        guard let rows = value as? [Row] else { throw ContentProtectionError.malformed }
        return rows
    }

    private static func id(_ value: Any?) throws -> UUID {
        guard let string = value as? String, let result = UUID(uuidString: string) else {
            throw ContentProtectionError.malformed
        }
        return result
    }

    private static func number(_ value: Any?) throws -> Int {
        guard let number = value as? NSNumber, let result = Int(exactly: number.doubleValue) else {
            throw ContentProtectionError.malformed
        }
        return result
    }

    private static func text(_ value: Any?, limit: Int = 4_000) throws -> String {
        guard let string = value as? String, string.utf8.count <= limit else { throw ContentProtectionError.malformed }
        return string
    }
}
