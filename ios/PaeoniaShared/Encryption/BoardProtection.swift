import Foundation

/// The board games' stake and marks (`backend/convex/boardGames.ts`). Moves,
/// dice, turns, colors and tallies stay readable to the server, because it
/// replays the rules. A stake is sealed by the starter for one game number of
/// one game row, and a mark by its owner for their own user id.
nonisolated enum BoardProtection {
    typealias Row = [String: Any]

    enum Route: String, CaseIterable {
        case games = "boardGames:get_board_games"
        case marks = "boardGames:get_board_game_marks"
        case history = "boardGames:get_board_game_history"
        case ensure = "boardGames:ensure_board_game"
        case move = "boardGames:make_move"
        case rematch = "boardGames:start_rematch"
        case setMark = "boardGames:set_board_game_mark"
    }

    static let stakeKind = "board_stake"
    static let markKind = "board_mark"
    /// The server's limits: 60 characters on one line, and 48 KB of drawing.
    static let maxStakeCharacters = 60
    static let maxMarkBytes = 48 * 1_024

    static func handles(_ path: String) -> Bool {
        Route(rawValue: path) != nil
    }

    static func protect(path: String, arguments: inout Row, encryption: PaeoniaEncryption) throws {
        switch Route(rawValue: path) {
        case .move: try protectStake(&arguments, encryption)
        case .setMark: try protectMark(&arguments, encryption)
        case .games, .marks, .history, .ensure, .rematch: return
        case .none: throw ContentProtectionError.wrongContext
        }
    }

    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        guard let route = Route(rawValue: path) else { throw ContentProtectionError.wrongContext }
        if route == .setMark { return }
        guard let row = value as? Row else { throw ContentProtectionError.malformed }
        switch route {
        case .games:
            try verifyOwner(row, encryption)
            value = try mapGames(row) { try revealGame($0, encryption) }
        case .ensure, .move, .rematch: value = try revealGame(row, encryption)
        case .history: value = try mapGames(row) { try revealHistoryEntry($0, encryption) }
        case .marks: value = try revealMarks(row, encryption)
        case .setMark: return
        }
    }

    private static func mapGames(_ row: Row, _ transform: (Row) throws -> Row) throws -> Row {
        guard let games = row["games"] as? [Row] else { throw ContentProtectionError.malformed }
        var result = row
        result["games"] = try games.map(transform)
        return result
    }

    /// One finished game in the shape of a `get_board_game_history` entry, as
    /// game chat (`gameConversations:get_game_conversation`) returns it.
    static func revealHistoryGame(_ value: inout Any, encryption: PaeoniaEncryption) throws {
        guard let row = value as? Row else { throw ContentProtectionError.malformed }
        value = try revealHistoryEntry(row, encryption)
    }

    // MARK: - Stake

    static func stakeBinding(gameID: UUID, gameNumber: Int, revision: UUID) -> ContentBinding {
        ContentBinding(
            stakeKind, object: "\(gameID.encryptionID):\(gameNumber)", revision: revision.encryptionID,
            audience: .shared
        )
    }

    /// The stake as the server checks it: trimmed, 1 to 60 characters, one line.
    static func validStake(_ text: String) throws -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let breaks = CharacterSet(charactersIn: "\n\r\u{85}\u{2028}\u{2029}")
        guard !trimmed.isEmpty, trimmed.unicodeScalars.count <= maxStakeCharacters,
              trimmed.unicodeScalars.allSatisfy({ !breaks.contains($0) })
        else { throw ContentProtectionError.malformed }
        return trimmed
    }

    private static func protectStake(_ arguments: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard present(arguments, "p_stake") else {
            arguments.removeValue(forKey: "p_game_number")
            return
        }
        guard let raw = arguments["p_stake"] as? String else { throw ContentProtectionError.malformed }
        // An empty stake means none, like on the server.
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            arguments.removeValue(forKey: "p_stake")
            arguments.removeValue(forKey: "p_game_number")
            return
        }
        guard let gameNumber = arguments["p_game_number"] as? Int, gameNumber >= 1 else {
            throw ContentProtectionError.malformed
        }
        let binding = try stakeBinding(
            gameID: id(arguments, "p_game_id"), gameNumber: gameNumber, revision: id(arguments, "p_client_operation_id")
        )
        arguments["p_stake"] = try encryption.sealText(validStake(raw), for: binding)
    }

    private static func openStake(
        _ row: Row, gameID: UUID, gameNumber: Int, author: UUID, _ encryption: PaeoniaEncryption
    ) throws -> Any {
        guard present(row, "stake") else { return NSNull() }
        let sealed = try string(row, "stake")
        // A stake from before the couple enrolled is never shown as if it were checked.
        guard sealed.hasPrefix("p1.") else { return NSNull() }
        let binding = try stakeBinding(gameID: gameID, gameNumber: gameNumber, revision: id(row, "stake_revision"))
        guard let text = try GameHistoryRead(encryption).text(sealed, for: binding, author: author) else {
            return NSNull()
        }
        guard try validStake(text) == text else { throw ContentProtectionError.malformed }
        return text
    }

    private static func revealGame(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let gameID = try id(row, "id")
        let starter = try id(row, "first_user_id")
        var result = row
        if present(row, "stake_by_user_id"), try id(row, "stake_by_user_id") != starter {
            throw ContentProtectionError.wrongContext
        }
        result["stake"] = try openStake(
            row, gameID: gameID, gameNumber: number(row, "game_number"), author: starter, encryption
        )
        if present(row, "previous") {
            guard var previous = row["previous"] as? Row else { throw ContentProtectionError.malformed }
            let previousNumber = try number(previous, "game_number")
            guard try previousNumber < number(row, "game_number") else { throw ContentProtectionError.wrongContext }
            previous["stake"] = try openStake(
                previous, gameID: gameID, gameNumber: previousNumber, author: id(previous, "first_user_id"), encryption
            )
            result["previous"] = previous
        }
        return result
    }

    private static func revealHistoryEntry(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        var result = row
        guard present(row, "stake"), try string(row, "stake").hasPrefix("p1.") else {
            result["stake"] = NSNull()
            return result
        }
        result["stake"] = try openStake(
            row, gameID: id(row, "game_id"), gameNumber: number(row, "game_number"),
            author: id(row, "first_user_id"), encryption
        )
        return result
    }

    // MARK: - Marks

    static func markBinding(owner: UUID, revision: UUID, audience: ContentAudience) -> ContentBinding {
        ContentBinding(markKind, object: owner.encryptionID, revision: revision.encryptionID, audience: audience)
    }

    /// Shared once the pair is verified, personal before the partner joins.
    private static func markAudience(_ identity: EncryptionIdentity) -> ContentAudience {
        identity.partnerID != nil && identity.coupleID != nil && identity.epochID != nil ? .shared : .personal
    }

    private static func protectMark(_ arguments: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard present(arguments, "p_drawing") else {
            arguments.removeValue(forKey: "p_revision")
            return
        }
        guard let base64 = arguments["p_drawing"] as? String, let data = Data(base64Encoded: base64),
              !data.isEmpty, data.count <= maxMarkBytes
        else { throw ContentProtectionError.malformed }
        let identity = try encryption.requireIdentity()
        let revision = try id(arguments, "p_revision")
        let binding = markBinding(owner: identity.userID, revision: revision, audience: markAudience(identity))
        arguments["p_drawing"] = try encryption.seal(data, for: binding)
    }

    private static func revealMarks(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let identity = try encryption.requireIdentity()
        guard try id(row, "user_id") == identity.userID else { throw ContentProtectionError.wrongContext }
        var result = row
        result["mine"] = try openMark(row["mine"], owner: identity.userID, mine: true, identity, encryption)
        if present(row, "partner") {
            guard let partner = identity.partnerID else { throw ContentProtectionError.wrongContext }
            result["partner"] = try openMark(row["partner"], owner: partner, mine: false, identity, encryption)
        }
        return result
    }

    private static func openMark(
        _ value: Any?, owner: UUID, mine: Bool, _ identity: EncryptionIdentity, _ encryption: PaeoniaEncryption
    ) throws -> Any {
        guard let value, !(value is NSNull) else { return NSNull() }
        guard var mark = value as? Row else { throw ContentProtectionError.malformed }
        let sealed = try string(mark, "drawing")
        // A mark from before the couple enrolled shows as the initial until it is drawn again.
        guard sealed.hasPrefix("p1.") else { return NSNull() }
        // Only the owner can read a personal mark. The partner's must be shared.
        let audience: ContentAudience = mine ? try encryption.inspect(sealed).binding.audience : .shared
        guard audience == .shared || audience == .personal else { throw ContentProtectionError.wrongContext }
        let binding = try markBinding(owner: owner, revision: id(mark, "drawing_revision"), audience: audience)
        guard let data = try GameHistoryRead(encryption).open(sealed, for: binding, author: owner) else {
            return NSNull()
        }
        guard !data.isEmpty, data.count <= maxMarkBytes else { throw ContentProtectionError.malformed }
        mark["drawing"] = data.base64EncodedString()
        // A mark drawn before pairing has to be saved again so the partner can see it.
        mark["needs_sharing"] = audience == .personal && markAudience(identity) == .shared
        return mark
    }

    // MARK: - Fields

    private static func verifyOwner(_ row: Row, _ encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        guard try id(row, "user_id") == identity.userID, try id(row, "couple_id") == identity.coupleID else {
            throw ContentProtectionError.wrongContext
        }
        if present(row, "partner_user_id"), try id(row, "partner_user_id") != identity.partnerID {
            throw ContentProtectionError.wrongContext
        }
    }

    private static func id(_ row: Row, _ key: String) throws -> UUID {
        guard let result = try UUID(uuidString: string(row, key)) else { throw ContentProtectionError.malformed }
        return result
    }

    private static func string(_ row: Row, _ key: String) throws -> String {
        guard let result = row[key] as? String else { throw ContentProtectionError.malformed }
        return result
    }

    private static func number(_ row: Row, _ key: String) throws -> Int {
        guard let result = row[key] as? Int else { throw ContentProtectionError.malformed }
        return result
    }

    private static func present(_ row: Row, _ key: String) -> Bool {
        row[key] != nil && !(row[key] is NSNull)
    }
}
