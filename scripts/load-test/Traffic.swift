import Foundation

extension Pair {
    // MARK: History

    /// Weeks of a couple's ordinary use, written now: chat with replies, photo stories the partner
    /// opens, notes, location fixes and finished games. Daily answers wait for the run.
    func history(_ plan: Couple.History) async throws {
        try await open()
        let thread = try await coupleThread(devices[0])
        for device in devices { try await enableSharing(device) }
        let failed = await conversation(thread: thread, each: plan.messages)
        for device in devices {
            for _ in 0..<plan.photos {
                let story = try await postPhoto(device)
                try await openPhoto(partner(of: device), story: story, author: device.userID)
            }
            for _ in 0..<plan.notes { try await setNote(device) }
            for _ in 0..<plan.fixes {
                try await reportLocation(device)
                try await reportBattery(device)
            }
        }
        try await startGames(devices[0])
        var finished = 0, turns = 0
        while finished < plan.games, turns < plan.games * 60 {
            turns += 1
            for device in devices {
                if try await playTurn(device) == .finished {
                    finished += 1
                    try await rematch(device)
                }
            }
        }
        guard failed * 20 <= plan.messages * 2 else { throw Couple.Stop(stage: "history chat failures") }
        Log.event(["k": "history", "c": couple, "games": finished, "chat_failures": failed])
    }

    /// A few messages from one partner, then a few from the other, one at a time as people type them.
    /// Both sending at once would collide on the thread row, which a real conversation rarely does.
    private func conversation(thread: UUID, each count: Int) async -> Int {
        var failed = 0, sent = [0, 0], speaker = Int.random(in: 0...1)
        var last: UUID?
        while sent[0] < count || sent[1] < count {
            if sent[speaker] >= count { speaker = 1 - speaker }
            for _ in 0..<min(Int.random(in: 1...4), count - sent[speaker]) {
                do {
                    let reply = (sent[0] + sent[1]) % 9 == 4 ? last : nil
                    last = try await sendMessage(devices[speaker], thread: thread, reply: reply)
                } catch {
                    failed += 1
                }
                sent[speaker] += 1
                // Holds setup near 4 messages a second per couple, so writing history leaves down-south headroom.
                try? await Task.sleep(for: .milliseconds(150))
            }
            speaker = 1 - speaker
        }
        return failed
    }

    // MARK: Board games

    nonisolated struct Game: Decodable {
        let id: UUID
        let kind: String
        let status: String
        let first: UUID
        let turn: UUID?
        let moves: [Int]
        let version: Int
        enum CodingKeys: String, CodingKey {
            case id, kind, status, moves, version, first = "first_user_id", turn = "turn_user_id"
        }
    }

    nonisolated struct Boards: Decodable {
        let games: [Game]
    }

    enum Turn { case waiting, moved, finished }

    func startGames(_ device: Device) async throws {
        let overview: Loose = try await device.query("games:get_games_overview")
        if overview["settings"] == nil {
            try await device.send("games:set_game_settings", ["p_play_style": "together", "p_language": "en"])
        }
        let _: Game = try await device.mutation("boardGames:ensure_board_game", ["p_kind": "connect_four"])
    }

    func currentGame(_ device: Device) async throws -> Game? {
        let boards: Boards = try await device.query("boardGames:get_board_games")
        return boards.games.first { $0.kind == "connect_four" }
    }

    /// One look at the board, and a move when it is this phone's turn.
    func playTurn(_ device: Device) async throws -> Turn {
        guard let game = try await currentGame(device), let board = ConnectFourBoard.replay(game.moves) else {
            return .waiting
        }
        if game.status == "finished" { return .finished }
        guard game.status == "playing", game.turn == device.userID else { return .waiting }
        let columns = (0..<7).compactMap { column in board.applying(column).map { (column, $0) } }
        guard let pick = columns.first(where: { $0.1.outcome?.winner == board.next }) ?? columns.randomElement() else {
            return .finished
        }
        let (op, _) = device.op()
        let next: Game = try await device.mutation("boardGames:make_move", JSON.object(op).merging([
            "p_game_id": .id(game.id), "p_expected_version": .integer(Int64(game.version)),
            "p_move": .integer(Int64(pick.0)),
        ]))
        return next.status == "finished" ? .finished : .moved
    }

    func rematch(_ device: Device) async throws {
        guard let game = try await currentGame(device), game.status == "finished" else { return }
        let (op, _) = device.op()
        try await device.send("boardGames:start_rematch", JSON.object(op).merging([
            "p_game_id": .id(game.id), "p_expected_version": .integer(Int64(game.version)),
        ]))
    }

    // MARK: Daily question

    /// Today's question, answered once by each person, as a couple does on opening the app.
    func answerDaily(_ device: Device) async throws {
        let rows: [Loose] = try await device.query("daily:get_today_daily_challenge_snapshot", ["p_day_key": .id(UUID())])
        func current(_ snapshot: Loose?) -> [String: Any?]? {
            (snapshot?["questions"] as? [Any?] ?? []).compactMap { $0 as? [String: Any?] }.first {
                $0["is_current_day"] as? Bool == true
            }
        }
        var snapshot = rows.first
        if current(snapshot) == nil {
            // Starting the day is a tap in the app, so the first person to open it today starts it.
            let (op, _) = device.op()
            let started: [Loose] = try await device.mutation("daily:start_daily_challenge_snapshot", .object(op))
            snapshot = started.first
        }
        let questions = snapshot?["questions"] as? [Any?] ?? []
        guard let question = current(snapshot), let raw = question["instance_id"] as? String, let instance = UUID(uuidString: raw) else {
            // Shape only, never the question or an answer.
            let rows = questions.compactMap { $0 as? [String: Any?] }
            Log.event(["k": "shape", "c": couple, "what": "daily", "rows": rows.count,
                       "keys": (snapshot?.value as? [String: Any?]).map { Array($0.keys).sorted() } ?? [],
                       "current": rows.map { String(describing: $0["is_current_day"] ?? nil) }])
            throw Couple.Stop(stage: "daily question")
        }
        if question["own_answer_id"] as? String != nil { return }
        let kinds = question["answer_kinds"] as? [Any?] ?? []
        let me = try device.identity
        var payload: [String: JSON] = [
            "answer_id": .id(UUID()), "expected_owner_id": .id(me.userID), "expected_couple_id": .id(me.coupleID!),
        ]
        // Every kind the question takes, as a full answer in the app does: an either-or pick always comes with it.
        let allowed = Set(kinds.compactMap { $0 as? String })
        if allowed.contains("text") { payload["text"] = .string(Text.message()) }
        if allowed.contains("either_or") { payload["option_choice"] = Bool.random() ? "a" : "b" }
        if allowed.contains("partner_choice") { payload["partner_choice_user_id"] = .id(Bool.random() ? me.userID : me.partnerID!) }
        guard !allowed.isDisjoint(with: ["text", "either_or", "partner_choice"]) else {
            Log.event(["k": "skip", "c": couple, "what": "daily answer kind"])
            return
        }
        let (op, _) = device.op()
        try await device.send("daily:submit_daily_answer", JSON.object(op).merging([
            "p_instance_id": .id(instance), "p_payload": .object(payload),
        ]))
    }
}
