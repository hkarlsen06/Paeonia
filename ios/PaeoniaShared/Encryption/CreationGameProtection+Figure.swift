import Foundation

nonisolated extension CreationGameProtection {
    static func protectIdea(_ row: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard present(row, "p_idea_id") || present(row, "p_idea_text") else { return }
        guard let index = row["p_part_index"] as? Int, (0...3).contains(index) else {
            throw ContentProtectionError.malformed
        }
        let item = try Item(
            object: id(row, "p_figure_id").encryptionID + ":" + id(row, "p_part_id").encryptionID + ":" + String(index),
            revision: id(row, "p_client_operation_id").encryptionID, encryption: encryption
        )
        row["p_idea_id"] = try item.seal(string(row, "p_idea_id"), as: .ideaID)
        row["p_idea_text"] = try item.seal(string(row, "p_idea_text"), as: .idea)
    }

    static func protectName(_ row: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard present(row, "p_name") else { return }
        let figure = try id(row, "p_figure_id").encryptionID
        let item = Item(object: figure, revision: figure, encryption: encryption)
        row["p_name"] = try item.seal(string(row, "p_name"), as: .name)
    }

    static func revealFigure(path: String, row source: Row, encryption: PaeoniaEncryption) throws -> Any {
        var row = source
        switch Route(rawValue: path) {
        case .figure:
            return try readFigure(row, finished: true, encryption: encryption) ?? NSNull()
        case .figureState:
            try verifyState(row, encryption)
            if let figure = row["current_figure"] as? Row {
                row["current_figure"] = try readFigure(figure, finished: false, encryption: encryption)
            }
            row["recent_figures"] = try finishedFigures(row["recent_figures"], encryption)
            try dealIdeas(&row, encryption)
        case .figures:
            row["figures"] = try finishedFigures(row["figures"], encryption)
        case .seen:
            guard row["legacy_withheld"] == nil else { throw ContentProtectionError.wrongContext }
            if present(row, "name") {
                row["name"] = try name(row, figure: id(row, "figure_id"), encryption: encryption)
            }
        default: throw ContentProtectionError.wrongContext
        }
        return row
    }

    private static func dealIdeas(_ row: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard let pool = row["ideas"] as? [Row], !pool.isEmpty else { return }
        guard let game = row["game"] as? Row, let number = game["figure_number"] as? Int,
              let index = game["part_index"] as? Int, pool.count >= 12,
              try id(game, "turn_user_id") == id(row, "user_id") else {
            throw ContentProtectionError.wrongContext
        }
        let turn = try "creature:\(id(game, "id").encryptionID):\(number):\(index)"
        let ordered = try deck(pool, key: "id", turn: turn, encryption: encryption)
        row["ideas"] = Array(ordered.prefix(12))
    }

    private static func finishedFigures(_ value: Any?, _ encryption: PaeoniaEncryption) throws -> [Row] {
        guard let figures = value as? [Row] else { throw ContentProtectionError.malformed }
        return try figures.compactMap { try readFigure($0, finished: true, encryption: encryption) }
    }

    private static func name(
        _ row: Row, figure: UUID, encryption: PaeoniaEncryption, read: GameHistoryRead? = nil
    ) throws -> String? {
        let item = Item(object: figure.encryptionID, revision: figure.encryptionID, encryption: encryption)
        return try item.open(string(row, "name"), as: .name, author: id(row, "named_by_user_id"), read: read)
    }

    private static func readFigure(_ row: Row, finished: Bool, encryption: PaeoniaEncryption) throws -> Row? {
        let read = GameHistoryRead(encryption)
        let figure = try id(row, "id")
        let starter = try id(row, "starter_user_id")
        guard let parts = row["parts"] as? [Row], present(row, "finished_at") == finished,
              finished ? parts.count == 4 : parts.count < 4 else {
            throw ContentProtectionError.wrongContext
        }
        let withheld = try WithheldGame(row, encryption, keeping: [
            "number", "starter_user_id", "created_at", "finished_at", "named_by_user_id", "my_reveal_seen_at", "parts",
        ], clearing: ["name"])
        if withheld != nil, !finished || !(row["finished_at"] is String) { throw ContentProtectionError.wrongContext }
        if present(row, "name") || present(row, "named_by_user_id") {
            guard finished, try id(row, "named_by_user_id") == id(parts[3], "drawer_user_id") else {
                throw ContentProtectionError.wrongContext
            }
        }
        var result = row
        if present(row, "name") {
            result["name"] = try name(row, figure: figure, encryption: encryption, read: read)
        }
        result["parts"] = try parts.enumerated().map { index, part in
            guard part["legacy_withheld"] == nil, part["part_index"] as? Int == index,
                  try (id(part, "drawer_user_id") == starter) == index.isMultiple(of: 2) else {
                throw ContentProtectionError.wrongContext
            }
            if let withheld {
                try withheld.check(part, keeping: ["part_index", "drawer_user_id", "created_at"], clearing: [
                    "strip_media_asset_id", "drawing_media_asset_id", "drawing_accessibility_text", "idea",
                ])
                return part
            }
            return try readPart(part, figure: figure, index: index, finished: finished, read: read)
        }
        if withheld != nil { return nil }
        return try read.result(result, finished: finished)
    }

    private static func readPart(
        _ part: Row, figure: UUID, index: Int, finished: Bool, read: GameHistoryRead
    ) throws -> Row {
        let encryption = read.encryption
        let author = try id(part, "drawer_user_id")
        let partID = try id(part, "id")
        if !finished {
            guard !present(part, "drawing_accessibility_text") else { throw ContentProtectionError.wrongContext }
            if try encryption.requireIdentity().userID != author {
                let hidden = ["idea", "idea_revision", "drawing_media_asset_id"]
                guard !hidden.contains(where: { present(part, $0) }) else { throw ContentProtectionError.wrongContext }
                return part
            }
        }
        var result = part
        if let idea = part["idea"] as? Row {
            let item = try Item(
                object: figure.encryptionID + ":" + partID.encryptionID + ":" + String(index),
                revision: id(part, "idea_revision").encryptionID, encryption: encryption
            )
            let key = try item.open(string(idea, "id"), as: .ideaID, author: author, read: read)
            let text = try item.open(string(idea, "text"), as: .idea, author: author, read: read)
            if let key, let text { result["idea"] = ["id": key, "text": text] }
        } else if present(part, "idea") || present(part, "idea_revision") {
            throw ContentProtectionError.malformed
        }
        if present(part, "drawing_accessibility_text") {
            let wire = try string(part, "drawing_accessibility_text")
            result["drawing_accessibility_text"] = try read.description(wire, object: partID, author: author)
        }
        return result
    }
}
