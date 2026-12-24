import Foundation

nonisolated extension DataExportRows {
    func readDaily(_ table: String, row: inout Row, missing: Missing) throws {
        switch table {
        case "daily_question_answers":
            try readAnswer(row: &row, missing: missing)
        case "first_day_drafts":
            try readFirstDay(row: &row, missing: missing)
        case "letters":
            try readLetter(row: &row, missing: missing)
        case "widget_drawing_revisions":
            try readDrawing(row: &row, draft: false, missing: missing)
        default:
            throw DataExportServiceError.integrity
        }
    }

    private func readAnswer(row: inout Row, missing: Missing) throws {
        try own(row, "user_id")
        let answer = try id(row, "id")
        let subject = row["answer_topic_id"] == nil ? "instance_id" : "answer_topic_id"
        let object = try answer + ":" + id(row, subject)
        let columns = [
            ("sealed_text", "text", "daily_text"),
            ("sealed_partner_choice", "selected_user_id", "daily_partner"),
            ("sealed_option_choice", "option", "daily_option")
        ]
        // The readable names exist only in the copy. One that arrives already filled in was never sealed.
        guard columns.allSatisfy({ row[$0.1] == nil }) else { throw DataExportServiceError.integrity }
        for (sealed, column, kind) in columns where row[sealed] != nil {
            row[column] = row.removeValue(forKey: sealed)
            let field = try Field(kind, object, id(row, "answer_revision"), audience: .gated)
            try text(column, field, row: &row, missing: missing)
        }
        if row["media_accessibility_text"] != nil {
            let field = Field("media_description", answer, nil, audience: .gated)
            try text("media_accessibility_text", field, row: &row, missing: missing)
        }
        row["answer_revision"] = nil
    }

    func readFirstDay(row: inout Row, missing: Missing) throws {
        try own(row, "user_id")
        if var answer = row["answer"] as? Row, answer["body"] != nil {
            let field = try Field(
                "first_day_answer", id(row, "question_version_id"), id(row, "answer_revision"), audience: .personal
            )
            try text("body", field, row: &answer, missing: missing)
            row["answer"] = answer
        }
        if var drawing = row["drawing"] as? Row {
            try readDrawing(row: &drawing, draft: true, missing: missing)
            row["drawing"] = drawing
        }
        row["answer_revision"] = nil
        for key in row.keys where key.hasPrefix("gift_") {
            row[key] = nil
        }
    }

    func readLetter(row: inout Row, missing: Missing) throws {
        try own(row, "author_user_id")
        guard row["template_key"] == nil else { throw DataExportServiceError.integrity }
        // The envelope line arrives as `locked_occasion`. A readable `occasion` was never sealed.
        guard row["occasion"] == nil else { throw DataExportServiceError.integrity }
        let item = try id(row, "id")
        if row["body"] != nil {
            let field = try Field("letter_body", item, id(row, "content_revision"), audience: .gated)
            try text("body", field, row: &row, missing: missing)
        }
        if let wire = row.removeValue(forKey: "sealed_template") {
            row["template_key"] = wire
            let field = try Field("letter_template", item, id(row, "content_revision"), audience: .gated)
            try text("template_key", field, row: &row, missing: missing)
            trimPadding("template_key", row: &row)
        }
        // The server takes the prefix off, because apps before 1.0.2 stop at a sealed value they don't know.
        if let locked = row.removeValue(forKey: "locked_occasion") {
            guard let locked = locked as? String, row["occasion"] == nil else { throw DataExportServiceError.integrity }
            row["occasion"] = "p1." + locked
            let field = try Field("letter_occasion", item, id(row, "content_revision"))
            try text("occasion", field, row: &row, missing: missing)
            trimPadding("occasion", row: &row)
            // "own:" or "key:" tells the app how to show the line. A reader needs only the line.
            if let wire = row["occasion"] as? String { row["occasion"] = String(wire.unicodeScalars.dropFirst(4)) }
        }
        row["content_revision"] = nil
    }

    func readDrawing(row: inout Row, draft: Bool, missing: Missing) throws {
        if !draft { try own(row, "author_user_id") }
        guard row["bounds"] != nil else { return }
        guard row["point_count"] == nil, row["stroke_count"] == nil,
              let bounds = row["bounds"] as? Row, let sealed = bounds["sealed"] as? String else {
            throw DataExportServiceError.integrity
        }
        let asset = try id(row, draft ? "media_asset_id" : "payload_media_asset_id")
        // A draft may already have a canvas row before the author's device grants shared access.
        let personal = try encryption.inspect(sealed).binding.audience == .personal
        guard !draft || personal else { throw DataExportServiceError.integrity }
        let field = Field(
            personal ? "widget_draft_bounds" : "widget_bounds", asset, asset, audience: personal ? .personal : .shared
        )
        var readable = Row()
        if let geometry = try object(sealed, field: field, row: row, as: "bounds", missing: missing) {
            for name in ["x", "y", "width", "height", "canvasSide"] {
                readable[name] = geometry[name]
            }
            row["stroke_count"] = geometry["strokeCount"]
            row["point_count"] = geometry["pointCount"]
        }
        if let description = bounds["accessibilityText"] {
            let revision = try id(row, draft ? "revision_id" : "id")
            let alt = Field("media_description", revision, nil, audience: personal ? .personal : .gated)
            readable["couple_id"] = row["couple_id"]
            readable["accessibilityText"] = description
            try text("accessibilityText", alt, row: &readable, missing: missing)
            readable["couple_id"] = nil
        }
        row["bounds"] = readable.isEmpty ? nil : readable
    }
}
