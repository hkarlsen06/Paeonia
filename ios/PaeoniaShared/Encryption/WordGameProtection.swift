import Foundation

/// Seals Mind Meld words and Consensio topics, spots and guesses before they
/// leave the phone, and opens them in reads and write receipts. The server
/// scores with keyed tags only this couple can make, and never sees a word, a
/// topic, a spot or a guess.
nonisolated enum WordGameProtection {
    typealias Row = [String: Any]
    /// The server's `SEALED_WORD_BYTES`: a sealed word is padded to it, so its length never shows.
    static let sealedWordBytes = 128
    /// The server's `EDIT_TAG_SLOTS`. A key longer than this sends only pads for edits.
    static let editTagSlots = 48

    private static let paths: Set<String> = [
        "mindMeld:lock_mind_meld_word", "mindMeld:get_mind_meld", "mindMeld:get_mind_meld_history",
        "consensio:place_consensio_spot", "consensio:guess_consensio_spot", "consensio:get_consensio",
        "consensio:get_consensio_history", "gameConversations:get_game_conversation",
    ]

    static func handles(_ path: String) -> Bool {
        paths.contains(path)
    }

    static func protect(path: String, arguments: inout [String: Any], encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        switch path {
        case "mindMeld:lock_mind_meld_word": try lockWord(&arguments, identity, encryption)
        case "consensio:place_consensio_spot": try placeSpot(&arguments, encryption)
        case "consensio:guess_consensio_spot": try guessSpot(&arguments, encryption)
        default: return
        }
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
    }

    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        switch path {
        case "mindMeld:get_mind_meld":
            value = try state(value, encryption, keys: ["current", "previous"]) { try $0.game($1) }
        case "mindMeld:get_mind_meld_history":
            value = try page(value, encryption, list: "games") { try $0.game($1) }
        case "consensio:get_consensio":
            let keys = ["current_round", "previous_round"]
            value = try state(value, encryption, keys: keys) { try $0.consensioRound($1) }
        case "consensio:get_consensio_history":
            value = try page(value, encryption, list: "rounds") { try $0.consensioRound($1) }
        case "consensio:place_consensio_spot", "consensio:guess_consensio_spot":
            let reader = try Reader(encryption)
            guard let receipt = try reader.consensioRound(value) else { throw ContentProtectionError.wrongContext }
            try reader.read.requireComplete()
            value = receipt
        case "gameConversations:get_game_conversation":
            value = try conversation(value, encryption)
        default:
            return
        }
    }

    /// A screen read: the couple and partner it names must be the verified ones.
    private static func state(
        _ value: Any, _ encryption: PaeoniaEncryption, keys: [String], _ open: (Reader, Any?) throws -> Row?
    ) throws -> Row {
        guard var state = value as? Row else { throw ContentProtectionError.malformed }
        if let user = state["user_id"], try id(user) != encryption.requireIdentity().userID {
            throw ContentProtectionError.wrongContext
        }
        for key in keys {
            let reader = try Reader(encryption, couple: state["couple_id"], partner: state["partner_user_id"])
            guard !(state[key] is NSNull) else { continue }
            guard let row = try open(reader, state[key]) else {
                state[key] = NSNull()
                continue
            }
            let finished = key == "current" ? ["melded", "ended"].contains(row["state"] as? String ?? "")
                : key != "current_round" || row["guessed_at"] is String
            state[key] = try reader.read.result(row, finished: finished) ?? NSNull()
        }
        return state
    }

    private static func page(
        _ value: Any, _ encryption: PaeoniaEncryption, list: String, _ open: (Reader, Any?) throws -> Row?
    ) throws -> Row {
        guard var page = value as? Row, let items = page[list] as? [Row] else { throw ContentProtectionError.malformed }
        page[list] = try items.compactMap { item -> Row? in
            let reader = try Reader(encryption)
            guard let row = try open(reader, item) else { return nil }
            return try reader.read.result(row)
        }
        return page
    }

    /// A finished result shown in the game chat. Other games' results pass through.
    private static func conversation(_ value: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        guard var item = value as? Row else {
            guard value is NSNull else { throw ContentProtectionError.malformed }
            return value
        }
        let kind = item["kind"] as? String
        guard kind == "mind_meld" || kind == "consensio" else { return item }
        let reader = try Reader(encryption)
        let result = try kind == "mind_meld" ? reader.game(item["result"]) : reader.consensioRound(item["result"])
        item["result"] = try result.flatMap { try reader.read.result($0) } ?? NSNull()
        return item
    }

    // MARK: - Mind Meld

    private static func lockWord(
        _ args: inout Row, _ identity: EncryptionIdentity, _ encryption: PaeoniaEncryption
    ) throws {
        let round = try id(args["p_round_id"]).encryptionID
        let revision = try id(args["p_client_operation_id"]).encryptionID
        guard let raw = args["p_word"] as? String else { throw ContentProtectionError.malformed }
        let word = MindMeldWord.normalized(raw)
        guard !word.isEmpty, MindMeldWord.validate(word, used: [:]) == nil, word.utf8.count <= sealedWordBytes else {
            throw ContentProtectionError.malformed
        }
        let padded = word + String(repeating: " ", count: sealedWordBytes - word.utf8.count)
        let binding = ContentBinding("mind_meld_word", object: round, revision: revision, audience: .gated)
        args["p_word"] = try encryption.sealText(padded, for: binding)
        args["p_word_tags"] = try wordTags(key: MindMeldWord.matchKey(word), round: round, user: identity.userID) {
            try encryption.authenticationCode(Data($0.utf8), domain: $1)
        }
    }

    /// The keyed tags the server compares (`sealedRoundOutcome`). Every tag is
    /// the first 32 hex characters of a code keyed by the couple and this round.
    /// Pads are codes of the person and a slot, so they never equal a partner's
    /// tag, and each list is sorted so no position shows.
    static func wordTags(
        key: String, round: String, user: UUID, mac: (_ data: String, _ domain: String) throws -> String
    ) throws -> Row {
        func tag(_ data: String, _ name: String) throws -> String {
            try String(mac(data, "mind_meld.\(round).\(name)").prefix(32))
        }
        func pad(_ slot: String) throws -> String {
            try tag("\(user.encryptionID):\(slot)", "pad")
        }
        func filled(_ tags: [String], _ name: String) throws -> [String] {
            var list = tags
            for slot in tags.count..<editTagSlots {
                try list.append(pad("\(name):\(slot)"))
            }
            return list.sorted()
        }
        let letters = Array(key.unicodeScalars)
        let editable = (5...editTagSlots).contains(letters.count)
        func without(_ index: Int) -> String {
            var text = String.UnicodeScalarView()
            text.append(contentsOf: letters[..<index])
            text.append(contentsOf: letters[(index + 1)...])
            return String(text)
        }
        let indices = editable ? Array(letters.indices) : []
        let substitutes = try indices.map { try tag("\($0):\(without($0))", "substitute") }
        var deletions: [String] = []
        for index in indices where !deletions.contains(without(index)) {
            deletions.append(without(index))
        }
        return try [
            "exact": tag(key, "exact"),
            "stem": tag(MindMeldWord.stemKey(key), "stem"),
            "edit": editable ? tag(key, "edit") : pad("edit"),
            "substitute": filled(substitutes, "substitute"),
            "delete": filled(deletions.map { try tag($0, "edit") }, "delete"),
        ]
    }

    /// Opens the rows of one couple, so every word and topic is checked against
    /// the people the phone already trusts rather than the ones a row names.
    struct Reader {
        let read: GameHistoryRead
        let me: UUID
        let partner: UUID

        init(_ encryption: PaeoniaEncryption, couple: Any? = nil, partner named: Any? = nil) throws {
            let identity = try encryption.requireIdentity()
            guard let partner = identity.partnerID, let coupleID = identity.coupleID else {
                throw ContentProtectionError.unverified
            }
            if let couple, try id(couple) != coupleID { throw ContentProtectionError.wrongContext }
            if let named, !(named is NSNull), try id(named) != partner { throw ContentProtectionError.wrongContext }
            read = GameHistoryRead(encryption)
            me = identity.userID
            self.partner = partner
        }

        func game(_ value: Any?) throws -> Row? {
            guard var game = value as? Row, let rounds = game["rounds"] as? [Row] else {
                throw ContentProtectionError.malformed
            }
            if let withheld = try WithheldGame(game, read.encryption, keeping: [
                "game_number", "state", "end_reason", "ended_by_user_id", "ended_at", "max_rounds",
                "my_end_seen_at", "meld_number", "is_record", "created_by_user_id", "created_at", "updated_at",
                "version", "rounds",
            ], clearing: []) {
                guard ["melded", "ended"].contains(game["state"] as? String ?? "") else {
                    throw ContentProtectionError.wrongContext
                }
                for round in rounds {
                    try withheld.check(round, keeping: [
                        "round_number", "state", "outcome", "counted_by_user_id", "my_locked_at", "partner_locked",
                        "partner_locked_at", "revealed_at", "my_reveal_seen_at",
                    ], clearing: ["my_word", "partner_word"])
                }
                return nil
            }
            game["rounds"] = try rounds.map(mindMeldRound)
            return game
        }

        /// A round of `get_mind_meld` or of the history. The partner's word
        /// must come only with a revealed round, and an outcome the words don't
        /// support is refused. A key longer than the edit slots, or a round
        /// that straddles a key change, can only score lower than the words.
        func mindMeldRound(_ source: Row) throws -> Row {
            var row = source
            guard row["legacy_withheld"] == nil else { throw ContentProtectionError.wrongContext }
            let round = try id(row["id"]).encryptionID
            let revealed = row["state"] == nil ? true : row["state"] as? String == "revealed"
            if !revealed, row["partner_word"] is String { throw ContentProtectionError.wrongContext }
            if revealed, !(row["my_word"] is String && row["partner_word"] is String) {
                throw ContentProtectionError.malformed
            }
            let mine = try word(row.removeValue(forKey: "my_word_revision"), row["my_word"], round: round, author: me)
            let theirs = try word(
                row.removeValue(forKey: "partner_word_revision"), row["partner_word"], round: round, author: partner
            )
            row["my_word"] = mine ?? NSNull()
            row["partner_word"] = theirs ?? NSNull()
            if let mine, let theirs, let claimed = (row["outcome"] as? String).flatMap(MindMeldWord.Outcome.init) {
                guard rank(claimed) <= rank(MindMeldWord.outcome(mine, theirs)) else {
                    throw ContentProtectionError.malformed
                }
            }
            return row
        }

        private func rank(_ outcome: MindMeldWord.Outcome) -> Int {
            switch outcome {
            case .miss: 0
            case .near: 1
            case .match: 2
            }
        }

        private func word(_ revision: Any?, _ value: Any?, round: String, author: UUID) throws -> String? {
            guard let wire = value as? String else {
                guard value == nil || value is NSNull, revision == nil else { throw ContentProtectionError.malformed }
                return nil
            }
            let binding = try ContentBinding(
                "mind_meld_word", object: round, revision: id(revision).encryptionID, audience: .gated
            )
            guard let padded = try read.text(wire, for: binding, author: author) else { return nil }
            let word = trimmingPadding(padded)
            guard padded.utf8.count == sealedWordBytes, MindMeldWord.normalized(word) == word,
                  !word.isEmpty, MindMeldWord.validate(word, used: [:]) == nil else {
                throw ContentProtectionError.malformed
            }
            return word
        }
    }

    // MARK: - Fields

    /// Drops the trailing spaces a sealed value was padded with.
    static func trimmingPadding(_ text: String) -> String {
        var trimmed = Substring(text)
        while trimmed.last == " " {
            trimmed.removeLast()
        }
        return String(trimmed)
    }

    static func id(_ value: Any?) throws -> UUID {
        guard let text = value as? String, let id = UUID(uuidString: text) else {
            throw ContentProtectionError.malformed
        }
        return id
    }

    static func whole(_ value: Any?) throws -> Int {
        guard let number = value as? NSNumber, let int = Int(exactly: number.doubleValue) else {
            throw ContentProtectionError.malformed
        }
        return int
    }
}
