import Foundation

nonisolated extension CreationGameProtection {
    static func protectOpening(_ row: inout Row, _ encryption: PaeoniaEncryption) throws {
        let item = try Item(
            object: id(row, "p_story_id").encryptionID,
            revision: id(row, "p_client_operation_id").encryptionID, encryption: encryption
        )
        guard present(row, "p_opening_id") || present(row, "p_opening_text") else { return }
        let choice = try string(row, "p_opening_id")
        row["p_choice_tag"] = try tag(choice, kind: "opening", encryption: encryption)
        row["p_opening_id"] = try item.seal(choice, as: .openingID)
        row["p_opening_text"] = try item.seal(string(row, "p_opening_text"), as: .opening)
    }

    static func protectLine(_ row: inout Row, _ encryption: PaeoniaEncryption) throws {
        let story = try id(row, "p_story_id").encryptionID
        let line = try id(row, "p_line_id").encryptionID
        let item = try Item(
            object: story + ":" + line, revision: id(row, "p_client_operation_id").encryptionID, encryption: encryption
        )
        row["p_text"] = try item.seal(string(row, "p_text"), as: .line)
        guard present(row, "p_dare_word") || present(row, "p_dare_word_id") else { return }
        row["p_dare_word"] = try item.seal(string(row, "p_dare_word"), as: .dare)
        if present(row, "p_dare_word_id") {
            let choice = try string(row, "p_dare_word_id")
            row["p_choice_tag"] = try tag(choice, kind: "word", encryption: encryption)
            row["p_dare_word_id"] = try item.seal(choice, as: .dareID)
        }
    }

    static func protectTitle(_ row: inout Row, _ encryption: PaeoniaEncryption) throws {
        let item = try Item(
            object: id(row, "p_story_id").encryptionID,
            revision: id(row, "p_client_operation_id").encryptionID, encryption: encryption
        )
        row["p_title"] = try item.seal(string(row, "p_title"), as: .title)
    }

    static func revealStory(path: String, row source: Row, encryption: PaeoniaEncryption) throws -> Any {
        var row = source
        switch Route(rawValue: path) {
        case .title:
            guard row["legacy_withheld"] == nil,
                  try id(row, "titled_by_user_id") == encryption.requireIdentity().userID else {
                throw ContentProtectionError.wrongContext
            }
            row["title"] = try title(row, story: id(row, "story_id"), encryption: encryption)
        case .story:
            return try readStory(row, encryption) ?? NSNull()
        case .storyState:
            try readState(&row, encryption)
        case .stories:
            guard let stories = row["stories"] as? [Row] else { throw ContentProtectionError.malformed }
            row["stories"] = try stories.compactMap { try readSummary($0, encryption) }
        default: throw ContentProtectionError.wrongContext
        }
        return row
    }

    private static func readState(_ row: inout Row, _ encryption: PaeoniaEncryption) throws {
        try verifyState(row, encryption)
        for key in ["current_story", "previous_story"] {
            guard present(row, key) else { continue }
            guard let story = row[key] as? Row else { throw ContentProtectionError.malformed }
            row[key] = try readStory(story, encryption) ?? NSNull()
        }
        try dealChoices(&row, encryption)
    }

    private static func readStory(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row? {
        let read = GameHistoryRead(encryption)
        let story = try id(row, "id")
        let starter = try id(row, "starter_user_id")
        let withheld = try WithheldGame(row, encryption, keeping: [
            "story_number", "starter_user_id", "state", "lines", "last_line_user_id", "titled_by_user_id",
            "finished_at", "seen_by_me", "created_at", "updated_at",
        ], clearing: ["opening_id", "opening_text", "title"])
        if withheld != nil, row["state"] as? String != "finished" { throw ContentProtectionError.wrongContext }
        var result = row
        if ["opening_id", "opening_text", "opening_revision"].contains(where: { present(row, $0) }) {
            let item = try Item(
                object: story.encryptionID, revision: id(row, "opening_revision").encryptionID, encryption: encryption
            )
            result["opening_id"] = try item.open(string(row, "opening_id"), as: .openingID, author: starter, read: read)
            result["opening_text"] = try item.open(
                string(row, "opening_text"), as: .opening, author: starter, read: read
            )
        }
        guard let lines = row["lines"] as? [Row], lines.count <= 20 else { throw ContentProtectionError.malformed }
        result["lines"] = try lines.enumerated().map { index, line in
            guard line["number"] as? Int == index + 1,
                  try (id(line, "author_user_id") == starter) == index.isMultiple(of: 2) else {
                throw ContentProtectionError.wrongContext
            }
            if let withheld {
                try withheld.check(line, keeping: ["number", "author_user_id", "created_at"],
                                   clearing: ["text", "dare_word"])
                return line
            }
            return try readLine(line, story: story, read: read)
        }
        if withheld != nil { return nil }
        if row["state"] as? String == "finished" || present(row, "title") || present(row, "title_revision") {
            result["title"] = try title(row, story: story, encryption: encryption, read: read)
        }
        return try read.result(result, finished: row["state"] as? String == "finished")
    }

    private static func readLine(_ row: Row, story: UUID, read: GameHistoryRead) throws -> Row {
        guard row["legacy_withheld"] == nil else { throw ContentProtectionError.wrongContext }
        let author = try id(row, "author_user_id")
        let item = try Item(
            object: story.encryptionID + ":" + id(row, "id").encryptionID,
            revision: id(row, "revision").encryptionID, encryption: read.encryption
        )
        var result = row
        result["text"] = try item.open(string(row, "text"), as: .line, author: author, read: read)
        if present(row, "dare_word") {
            result["dare_word"] = try item.open(string(row, "dare_word"), as: .dare, author: author, read: read)
        }
        return result
    }

    private static func title(
        _ row: Row, story: UUID, encryption: PaeoniaEncryption, read: GameHistoryRead? = nil
    ) throws -> String? {
        let item = try Item(
            object: story.encryptionID, revision: id(row, "title_revision").encryptionID, encryption: encryption
        )
        return try item.open(string(row, "title"), as: .title, author: id(row, "titled_by_user_id"), read: read)
    }

    private static func readSummary(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row? {
        let read = GameHistoryRead(encryption)
        let story = try id(row, "id")
        if try WithheldGame(row, encryption, keeping: ["story_number", "line_count", "finished_at"],
                            clearing: ["title", "first_line"]) != nil { return nil }
        let line = present(row, "first_line_id") ? try id(row, "first_line_id") : nil
        let item = try Item(
            object: story.encryptionID + (line.map { ":" + $0.encryptionID } ?? ""),
            revision: id(row, "first_line_revision").encryptionID, encryption: encryption
        )
        var result = row
        result["first_line"] = try item.open(
            string(row, "first_line"), as: line == nil ? .opening : .line,
            author: id(row, "first_line_author_id"), read: read
        )
        result["title"] = try title(row, story: story, encryption: encryption, read: read)
        return try read.result(result)
    }

    private static func tag(_ id: String, kind: String, encryption: PaeoniaEncryption) throws -> String {
        try encryption.authenticationCode(Data(id.utf8), domain: "story_chain." + kind)
    }

    /// The deck order is stable for this turn. Only the phones can recognize
    /// previously chosen entries, even when just a few remain.
    private static func dealChoices(_ row: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard present(row, "opening_choices") || present(row, "word_choices") else { return }
        guard let tags = row.removeValue(forKey: "used_choice_tags") as? [String],
              let language = row.removeValue(forKey: "choice_language") as? String, ["en", "nb"].contains(language)
        else { throw ContentProtectionError.malformed }
        let used = Set(tags)
        let kind = present(row, "opening_choices") ? "opening" : "word"
        let field = kind + "_choices"
        guard let pool = row[field] as? [Row], pool.count >= 3, let game = row["game"] as? Row,
              let number = game["turn_number"] as? Int else { throw ContentProtectionError.malformed }
        guard try id(game, "turn_user_id") == id(row, "user_id"),
              present(row, "opening_choices") != present(row, "word_choices") else {
            throw ContentProtectionError.wrongContext
        }
        let turn = try "story:\(id(game, "id").encryptionID):\(number):\(kind):\(language)"
        let ordered = try deck(pool, key: kind + "_id", turn: turn, encryption: encryption)
        var choices = [Row]()
        for entry in ordered {
            let entryID = try string(entry, kind + "_id")
            if try !used.contains(tag(entryID, kind: kind, encryption: encryption)) {
                choices.append(entry)
                if choices.count == 3 { break }
            }
        }
        if choices.count < 3 { choices = Array(ordered.prefix(3)) }
        row[field] = choices.map { $0.merging(["language": language]) { _, new in new } }
    }
}
