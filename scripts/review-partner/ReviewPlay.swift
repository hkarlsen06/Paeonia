import Foundation

@MainActor
enum ReviewPlay {
    private nonisolated static let kind = "connect_four"

    private nonisolated struct Game: Decodable {
        let id: UUID
        let kind: String
        let status: String
        let first: UUID
        let turn: UUID?
        let moves: [Int]
        let version: Int

        enum CodingKeys: String, CodingKey {
            case id, kind, status, moves, version
            case first = "first_user_id"
            case turn = "turn_user_id"
        }

        func playing(_ identity: EncryptionIdentity) throws -> ConnectFourBoard? {
            guard kind == ReviewPlay.kind, first == identity.userID || first == identity.partnerID,
                  let board = ConnectFourBoard.replay(moves) else { throw ContentProtectionError.malformed }
            if status == "finished", board.outcome != nil, turn == nil { return nil }
            let second = first == identity.userID ? identity.partnerID : identity.userID
            guard status == "playing", board.outcome == nil, turn == (board.next == .one ? first : second)
            else { throw ContentProtectionError.wrongContext }
            return board
        }
    }

    private nonisolated struct Boards: Decodable {
        let user: UUID
        let partner: UUID
        let couple: UUID
        let games: [Game]

        enum CodingKeys: String, CodingKey {
            case games
            case user = "user_id"
            case partner = "partner_user_id"
            case couple = "couple_id"
        }
    }

    private nonisolated struct Move: Encodable {
        let game: Game
        let column: Int
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)

        enum CodingKeys: String, CodingKey {
            case game = "p_game_id"
            case version = "p_expected_version"
            case column = "p_move"
        }

        func encode(to encoder: Encoder) throws {
            var values = encoder.container(keyedBy: CodingKeys.self)
            try values.encode(game.id, forKey: .game)
            try values.encode(game.version, forKey: .version)
            try values.encode(column, forKey: .column)
            try ClientOperationFields(operation).encode(to: encoder)
        }
    }

    static func turn(client: PaeoniaConvexClient, openGame: Bool) async throws -> ConnectFourBoard? {
        let identity = try client.encryption.requireOnlineIdentity()
        guard identity.epochID != nil, let reviewer = identity.partnerID else {
            throw ContentProtectionError.unverified
        }
        let boards: Boards = try await client.query("boardGames:get_board_games")
        guard boards.user == identity.userID, boards.partner == reviewer, boards.couple == identity.coupleID
        else { throw ContentProtectionError.wrongContext }
        var current = boards.games.first { $0.kind == kind }
        if openGame, current == nil {
            current = try await start(client)
        }
        let board = try current?.playing(identity)
        let moving = board != nil && current?.turn == identity.userID
        try await heartbeat(
            client, device: identity.deviceID, playing: board != nil, active: openGame || moving
        )
        guard let game = current, let board else { return nil }
        if !moving { return board }
        let next: Game = try await client.mutation(
            "boardGames:make_move", args: Move(game: game, column: try move(on: board))
        )
        guard next.id == game.id else { throw ContentProtectionError.wrongContext }
        return try next.playing(identity)
    }

    private static func start(_ client: PaeoniaConvexClient) async throws -> Game {
        nonisolated struct Overview: Decodable {
            nonisolated struct Settings: Decodable { let language: String }
            let settings: Settings?
        }
        let overview: Overview = try await client.query("games:get_games_overview")
        if overview.settings == nil {
            try await client.mutation("games:set_game_settings", args: ["p_play_style": "together", "p_language": "en"])
        }
        return try await client.mutation("boardGames:ensure_board_game", args: ["p_kind": kind])
    }

    // Take a win, then prefer the center without giving away a win on the next turn.
    static func move(on board: ConnectFourBoard) throws -> Int {
        let columns = [3, 2, 4, 1, 5, 0, 6]
        let turns = columns.compactMap { column in board.applying(column).map { (column, $0) } }
        if let win = turns.first(where: { $0.1.outcome?.winner == board.next }) { return win.0 }
        let safe = turns.first { _, next in
            !columns.contains { next.applying($0)?.outcome?.winner == next.next }
        }
        if let safe { return safe.0 }
        guard let fallback = turns.first else { throw ContentProtectionError.malformed }
        return fallback.0
    }

    private struct Heartbeats {
        var app: ContinuousClock.Instant?
        var game: ContinuousClock.Instant?
    }
    private static var beats: [UUID: Heartbeats] = [:]

    private static func heartbeat(
        _ client: PaeoniaConvexClient, device: UUID, playing: Bool, active: Bool
    ) async throws {
        nonisolated struct Presence: Decodable {
            nonisolated struct Place: Decodable { let games: [String] }
            let partner: Place?
        }
        let now = ContinuousClock.now
        var last = beats[device] ?? Heartbeats()
        let due = last.app.map { now - $0 >= .seconds(12) } ?? true
        if due {
            try await setApp(client, present: true)
            last.app = now
        }
        guard active || due || !playing else { return }
        var here = active && playing
        if !here, playing {
            let row: Presence = try await client.query("appPresence:get_partner_presence")
            here = row.partner?.games.contains(kind) == true
        }
        if here != (last.game != nil) || last.game.map({ now - $0 >= .seconds(30) }) == true {
            try await setGame(client, present: here)
            last.game = here ? now : nil
        }
        beats[device] = last
    }

    static func leave(client: PaeoniaConvexClient) async throws {
        let device = try client.encryption.requireOnlineIdentity().deviceID
        beats.removeValue(forKey: device)
        try await setGame(client, present: false)
        try await setApp(client, present: false)
    }

    private static func setApp(_ client: PaeoniaConvexClient, present: Bool) async throws {
        let args: [String: Bool?] = ["p_present": present, "p_drawing": false, "p_memory_photo": nil]
        try await client.mutation("appPresence:set_app_presence", args: args)
    }

    private static func setGame(_ client: PaeoniaConvexClient, present: Bool) async throws {
        nonisolated struct Request: Encodable {
            let kind: String
            let present: Bool

            enum CodingKeys: String, CodingKey {
                case kind = "p_kind"
                case present = "p_present"
            }
        }
        try await client.mutation("games:set_game_presence", args: Request(kind: kind, present: present))
    }
}
