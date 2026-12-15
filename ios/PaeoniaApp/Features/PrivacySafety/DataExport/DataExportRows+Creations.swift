import Foundation

nonisolated extension DataExportRows {
    func readCreation(_ table: String, row: inout Row, missing: Missing) throws {
        switch table {
        case "story_chain_stories":
            try readChain(row: &row, missing: missing)
        case "exquisite_corpse_parts":
            try readCreaturePart(row: &row, missing: missing)
        case "exquisite_corpse_figures":
            if let wire = row["name"] as? String {
                try author(of: wire, is: id(row, "named_by_user_id"))
                let figure = try id(row, "id")
                let field = Field("creature_name", figure, figure, shared: true)
                try text("name", field, row: &row, missing: missing)
            }
        default:
            throw DataExportServiceError.integrity
        }
    }

    private func readChain(row: inout Row, missing: Missing) throws {
        let story = try id(row, "id")
        for (key, kind) in [("opening_id", "story_opening_id"), ("opening_text", "story_opening")] {
            guard let value = row[key] as? String else { continue }
            try author(of: value, is: id(row, "starter_user_id"))
            let field = try Field(kind, story, id(row, "opening_revision"), shared: true)
            try text(key, field, row: &row, missing: missing)
            trimPadding(key, row: &row)
        }
        if let title = row["title"] as? String {
            try author(of: title, is: id(row, "titled_by_user_id"))
            let field = try Field("story_title", story, id(row, "title_revision"), shared: true)
            try text("title", field, row: &row, missing: missing)
        }
        guard let lines = row["lines"] as? [Row] else { throw DataExportServiceError.integrity }
        let couple = try id(row, "couple_id")
        row["lines"] = try lines.map { line in
            try readLine(line, story: story, couple: couple, missing: missing)
        }
        row["opening_revision"] = nil
        row["title_revision"] = nil
    }

    private func readLine(_ source: Row, story: String, couple: String, missing: Missing) throws -> Row {
        let keys = [("text", "story_line"), ("dare_word", "story_dare"), ("dare_word_id", "story_dare_id")]
        guard try id(source, "author_user_id") == requester.encryptionID else {
            guard source["text_included"] as? Bool == false,
                  keys.allSatisfy({ source[$0.0] == nil }) else { throw DataExportServiceError.integrity }
            return source
        }
        var line = source
        line["couple_id"] = couple
        let object = try story + ":" + id(line, "id")
        for (key, kind) in keys where line[key] != nil {
            let field = try Field(kind, object, id(line, "revision"))
            try text(key, field, row: &line, missing: missing)
            if key != "text" { trimPadding(key, row: &line) }
        }
        line["couple_id"] = nil
        line["revision"] = nil
        return line
    }

    private func readCreaturePart(row: inout Row, missing: Missing) throws {
        try own(row, "drawer_user_id")
        guard let index = row["part_index"] as? Int else { throw DataExportServiceError.integrity }
        let item = try id(row, "id")
        let object = try id(row, "figure_id") + ":" + item + ":" + String(index)
        for (key, kind) in [("idea_id", "creature_idea_id"), ("idea_text", "creature_idea")] where row[key] != nil {
            let field = try Field(kind, object, id(row, "idea_revision"), audience: .gated)
            try text(key, field, row: &row, missing: missing)
            trimPadding(key, row: &row)
        }
        if row["drawing_accessibility_text"] != nil {
            let field = Field("media_description", item, nil, audience: .gated)
            try text("drawing_accessibility_text", field, row: &row, missing: missing)
        }
        row["idea_revision"] = nil
    }

    func trimPadding(_ key: String, row: inout Row) {
        if var text = row[key] as? String {
            while text.last == " " { text.removeLast() }
            row[key] = text
        }
    }
}
