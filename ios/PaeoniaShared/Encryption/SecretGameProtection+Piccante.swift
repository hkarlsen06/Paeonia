import CryptoKit
import Foundation

/// Piccante: each hider commits to every tile and seals one opening per tile. The server releases
/// a tile's openings once it is bitten, the partner's opening for one's own sniff, and both chilis
/// and notes with the result.
nonisolated extension SecretGameProtection {
    static let piccantePaths: Set<String> = [
        "piccante:get_piccante", "piccante:ensure_piccante_game", "piccante:choose_piccante_size",
        "piccante:hide_piccante_chili", "piccante:bite_piccante_chocolate", "piccante:sniff_piccante_chocolate",
        "piccante:start_piccante_rematch", "piccante:mark_piccante_result_seen", "piccante:resolve_piccante_bite",
        "piccante:get_piccante_result"
    ]

    static let openingBytes = 17
    static let noteBytes = 240

    struct TileCommitment {
        let game: UUID
        let number: Int
        let hider: UUID

        func value(tile: Int, chili: Bool, salt: Data) -> String {
            let text = [
                "piccante_tile", game.encryptionID, String(number), hider.encryptionID, String(tile),
                chili ? "1" : "0", hex(salt)
            ].joined(separator: ":")
            return hex(SHA256.hash(data: Data(text.utf8)))
        }
    }

    static func tileBinding(_ object: String, _ tile: Int, _ revision: String) -> ContentBinding {
        ContentBinding("piccante_tile", object: "\(object):\(tile)", revision: revision, audience: .gated)
    }

    /// Commits to every tile and seals each tile's opening, the hider's tile and the note.
    /// The salts come from a personal envelope the retry store keeps for this operation, so a
    /// retry sends identical bytes. That envelope never leaves the phone.
    static func protectHide(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        let (me, _) = try members(encryption)
        let game = try id(args["p_game_id"])
        let number = try integer(args["p_game_number"], in: 1...Int(Int32.max))
        let size = try integer(args["p_size"], in: 3...5)
        let tile = try integer(args["p_tile"], in: 0...(size * size - 1))
        let note = try piccanteNote(args["p_note"])
        let revision = try id(args["p_client_operation_id"]).encryptionID
        let object = "\(game.encryptionID):\(number)"
        let seedWire = try encryption.seal(
            Data("piccante_seed".utf8),
            for: ContentBinding("piccante_seed", object: object, revision: revision, audience: .personal))
        let seed = SymmetricKey(data: SHA256.hash(data: Data(seedWire.utf8)))
        let salts = (0..<size * size).map {
            Data(HMAC<SHA256>.authenticationCode(for: Data("piccante_salt:\($0)".utf8), using: seed).prefix(16))
        }
        let commitment = TileCommitment(game: game, number: number, hider: me)
        let openings = try salts.enumerated().map { cell, salt in
            try encryption.seal(Data([cell == tile ? 1 : 0]) + salt, for: tileBinding(object, cell, revision))
        }
        let chili = ContentBinding("piccante_chili", object: object, revision: revision, audience: .gated)
        let sealedNote = ContentBinding("piccante_note", object: object, revision: revision, audience: .gated)
        args["p_sealed_hide"] = [
            "revision": revision,
            "commitments": salts.enumerated().map { commitment.value(tile: $0, chili: $0 == tile, salt: $1) },
            "openings": openings,
            "chili": try encryption.seal(Data([UInt8(tile)]) + salts[tile], for: chili),
            "note": try encryption.seal(padded(Data(note.utf8), bytes: noteBytes), for: sealedNote)
        ] as Row
        args.removeValue(forKey: "p_tile")
        args.removeValue(forKey: "p_note")
    }

    /// One line of up to 60 characters, the same rule the server applied to legacy notes. Empty is no note.
    private static func piccanteNote(_ raw: Any?) throws -> String {
        guard !absent(raw) else { return "" }
        guard let text = raw as? String else { throw ContentProtectionError.malformed }
        let note = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let lineBreaks = CharacterSet.controlCharacters.union(CharacterSet(charactersIn: "\u{2028}\u{2029}"))
        guard note.unicodeScalars.count <= 60, note.rangeOfCharacter(from: lineBreaks) == nil else {
            throw ContentProtectionError.malformed
        }
        return note
    }

    static func piccanteState(_ raw: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        var state = try row(raw)
        let (me, partner) = try members(encryption)
        guard try id(state["user_id"]) == me, try id(state["partner_user_id"]) == partner else {
            throw ContentProtectionError.wrongContext
        }
        if let couple = state["couple_id"], try id(couple) != encryption.requireIdentity().coupleID {
            throw ContentProtectionError.wrongContext
        }
        state["game"] = try piccanteGame(state["game"], encryption)
        state["unseen_result"] = try piccanteGame(state["unseen_result"], encryption)
        return state
    }

    /// Opens what the server released into `my_chili`, `my_note`, `my_sniff`, `chilis` and, while a
    /// bite waits, `resolution`: both openings for that tile, which this phone sends to settle it.
    static func piccanteGame(
        _ raw: Any?, _ encryption: PaeoniaEncryption, historical: Bool = false
    ) throws -> Any {
        guard let raw, !(raw is NSNull) else { return NSNull() }
        var game = try row(raw)
        if try withheldResult(game, encryption) { return NSNull() }
        // A legacy server field never stands in for an envelope.
        guard absent(game["my_chili"]), absent(game["my_note"]), absent(game["my_sniff"]),
              (game["chilis"] as? [Any])?.isEmpty == true else { throw ContentProtectionError.malformed }
        // Only a round with nothing hidden yet reaches an encrypted account without envelopes.
        guard let sealed = game.removeValue(forKey: "sealed") else {
            guard ["choosing", "hiding"].contains(game["phase"] as? String ?? ""),
                  game["partner_hidden"] as? Bool != true else { throw ContentProtectionError.malformed }
            return game
        }
        let reader = try PiccanteReader(game: game, sealed: row(sealed), encryption: encryption)
        try reader.reveal(into: &game)
        let finished = historical || game["phase"] as? String == "finished"
        return try reader.read.result(game, finished: finished) ?? NSNull()
    }

    private static func withheldResult(_ game: Row, _ encryption: PaeoniaEncryption) throws -> Bool {
        guard let hidden = try WithheldGame(game, encryption, keeping: [
            "game_number", "version", "starter_user_id", "turn_user_id", "phase", "size", "partner_hidden",
            "bites", "chilis", "winner_user_id", "loser_user_id", "my_wins", "partner_wins", "games_finished",
            "started_at", "finished_at",
        ], clearing: ["my_chili", "my_note", "my_sniff"]) else { return false }
        guard game["finished_at"] is String, absent(game["turn_user_id"]), game["starter_user_id"] is String,
              (game["chilis"] as? [Any])?.isEmpty == true, let bites = game["bites"] as? [Row] else {
            throw ContentProtectionError.wrongContext
        }
        if game["phase"] as? String == "finished" {
            try hidden.requireOpponents(game["winner_user_id"], game["loser_user_id"])
        } else {
            // A masked result still has a finish time, with no turn or disclosed winner.
            guard game["phase"] as? String == "biting", absent(game["winner_user_id"]),
                  absent(game["loser_user_id"]) else { throw ContentProtectionError.wrongContext }
        }
        for bite in bites {
            try hidden.check(bite, keeping: ["tile", "user_id", "play_at"], clearing: [], id: nil)
        }
        return true
    }
}

/// One encrypted Piccante view: the hiders' commitments, and every envelope checked against them.
nonisolated private struct PiccanteReader {
    typealias Row = SecretGameProtection.Row
    typealias Protection = SecretGameProtection

    struct Hider {
        let revision: String
        let commitments: [String]
    }

    struct Opened {
        let chili: Bool
        let salt: Data
    }

    let sealed: Row
    let read: GameHistoryRead
    private let tiles: GameHistoryRead
    let me: UUID
    let partner: UUID
    let game: UUID
    let number: Int
    let cells: Int
    let object: String
    let hiders: [UUID: Hider]

    init(game view: Row, sealed: Row, encryption: PaeoniaEncryption) throws {
        self.sealed = sealed
        read = GameHistoryRead(encryption)
        // A history grant can restore both committed chilis and their notes.
        // It never grants individual tile secrets, used only during play.
        if view["phase"] as? String == "finished" {
            guard Protection.absent(sealed["pending_bite"]) else { throw ContentProtectionError.wrongContext }
            tiles = GameHistoryRead(encryption)
        } else {
            tiles = read
        }
        (me, partner) = try Protection.members(encryption)
        game = try Protection.id(view["id"])
        number = try Protection.integer(view["game_number"], in: 1...Int(Int32.max))
        let size = try Protection.absent(view["size"]) ? 0 : Protection.integer(view["size"], in: 3...5)
        cells = size * size
        object = "\(game.encryptionID):\(number)"
        var hiders: [UUID: Hider] = [:]
        for entry in try Self.list(sealed["hiders"]) {
            let user = try Self.author(entry["user_id"], me, partner)
            guard let revision = entry["revision"] as? String, let commitments = entry["commitments"] as? [String],
                  commitments.count == cells, hiders[user] == nil,
                  commitments.allSatisfy({ $0.utf8.count == 64 && $0.allSatisfy(\.isHexDigit) }) else {
                throw ContentProtectionError.malformed
            }
            hiders[user] = Hider(revision: try Protection.id(revision).encryptionID, commitments: commitments)
        }
        self.hiders = hiders
    }

    func reveal(into game: inout Row) throws {
        for key in ["mine", "sniff", "pending_bite"] where !Protection.absent(sealed[key]) {
            guard sealed[key] is Row else { throw ContentProtectionError.malformed }
        }
        if let mine = sealed["mine"] as? Row {
            game["my_chili"] = try chiliTile(mine["chili"], user: me)
            game["my_note"] = try note(mine["note"], user: me)
        }
        var released: [UUID: [Int: Opened]] = [:]
        for entry in try Self.list(sealed["openings"]) {
            let user = try Self.author(entry["user_id"], me, partner)
            let tile = try Protection.integer(entry["tile"], in: 0...24)
            released[user, default: [:]][tile] = try opening(entry["value"], user: user, tile: tile)
        }
        if let sniff = sealed["sniff"] as? Row {
            let tile = try Protection.integer(sniff["tile"], in: 0...24)
            guard try Protection.id(sniff["user_id"]) == partner else { throw ContentProtectionError.wrongContext }
            if let answer = try opening(sniff["value"], user: partner, tile: tile) {
                game["my_sniff"] = ["tile": tile, "has_chili": answer.chili] as Row
            }
        }
        game["chilis"] = try results(finished: game["phase"] as? String == "finished")
        if let pending = sealed["pending_bite"] as? Row {
            try read.requireComplete()
            game["resolution"] = try settlement(pending, released)
        }
    }

    private func results(finished: Bool) throws -> [Row] {
        let rows = try Self.list(sealed["results"])
        guard rows.count == (finished ? 2 : 0) else { throw ContentProtectionError.malformed }
        var users = Set<UUID>()
        return try rows.map { entry -> Row in
            let user = try Self.author(entry["user_id"], me, partner)
            guard users.insert(user).inserted else { throw ContentProtectionError.malformed }
            let tile = try chiliTile(entry["chili"], user: user)
            let note = try note(entry["note"], user: user)
            return ["tile": tile ?? NSNull(), "user_id": user.encryptionID, "note": note]
        }
    }

    private func settlement(_ pending: Row, _ released: [UUID: [Int: Opened]]) throws -> Row {
        let tile = try Protection.integer(pending["tile"], in: 0...24)
        _ = try Self.author(pending["user_id"], me, partner)
        let openings = try [me, partner].map { user -> Row in
            guard let found = released[user]?[tile] else { throw ContentProtectionError.malformed }
            return ["user_id": user.encryptionID, "chili": found.chili, "salt": Protection.hex(found.salt)]
        }
        return ["tile": tile, "openings": openings]
    }

    private func hider(_ user: UUID) throws -> Hider {
        guard let found = hiders[user] else { throw ContentProtectionError.malformed }
        return found
    }

    private func check(_ user: UUID, tile: Int, chili: Bool, salt: Data) throws {
        let expected = Protection.TileCommitment(game: game, number: number, hider: user)
            .value(tile: tile, chili: chili, salt: salt)
        guard try hider(user).commitments[tile] == expected else { throw ContentProtectionError.invalidSignature }
    }

    private func opening(_ value: Any?, user: UUID, tile: Int) throws -> Opened? {
        guard let wire = value as? String, (0..<cells).contains(tile) else { throw ContentProtectionError.malformed }
        let binding = Protection.tileBinding(object, tile, try hider(user).revision)
        guard let data = try tiles.open(wire, for: binding, author: user) else { return nil }
        guard data.count == Protection.openingBytes, data[data.startIndex] <= 1 else {
            throw ContentProtectionError.malformed
        }
        let result = Opened(chili: data[data.startIndex] == 1, salt: Data(data.dropFirst()))
        try check(user, tile: tile, chili: result.chili, salt: result.salt)
        return result
    }

    private func chiliTile(_ value: Any?, user: UUID) throws -> Int? {
        guard let wire = value as? String else { throw ContentProtectionError.malformed }
        let revision = try hider(user).revision
        let binding = ContentBinding("piccante_chili", object: object, revision: revision, audience: .gated)
        guard let data = try read.open(wire, for: binding, author: user) else { return nil }
        guard data.count == Protection.openingBytes, Int(data[data.startIndex]) < cells else {
            throw ContentProtectionError.malformed
        }
        let tile = Int(data[data.startIndex])
        try check(user, tile: tile, chili: true, salt: Data(data.dropFirst()))
        return tile
    }

    private func note(_ value: Any?, user: UUID) throws -> Any {
        guard let wire = value as? String else { throw ContentProtectionError.malformed }
        let revision = try hider(user).revision
        let binding = ContentBinding("piccante_note", object: object, revision: revision, audience: .gated)
        guard let data = try read.open(wire, for: binding, author: user) else { return NSNull() }
        guard data.count == Protection.noteBytes, let text = String(data: data, encoding: .utf8) else {
            throw ContentProtectionError.malformed
        }
        let trimmed = String(text.reversed().drop { $0 == " " }.reversed())
        return trimmed.isEmpty ? NSNull() : trimmed
    }

    private static func list(_ raw: Any?) throws -> [Row] {
        guard let values = raw as? [Row] else { throw ContentProtectionError.malformed }
        return values
    }

    private static func author(_ raw: Any?, _ me: UUID, _ partner: UUID) throws -> UUID {
        let user = try Protection.id(raw)
        guard user == me || user == partner else { throw ContentProtectionError.wrongContext }
        return user
    }
}
