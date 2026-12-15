import Foundation

/// Export is a separate read path. Author-only history uses the author's archive key after
/// separation. A partner's sealed choice must never become readable by moving it into a shared row.
nonisolated struct DataExportRows {
    typealias Row = [String: Any]
    typealias Missing = (DataExportGap) -> Void

    let requester: UUID
    let encryption: PaeoniaEncryption
    let media: DataExportMedia

    struct Field {
        let kind: String
        let object: String
        let revision: String?
        let audience: ContentAudience
        let shared: Bool

        init(
            _ kind: String, _ object: String, _ revision: String?,
            audience: ContentAudience = .shared, shared: Bool = false
        ) {
            self.kind = kind
            self.object = object
            self.revision = revision
            self.audience = audience
            self.shared = shared
        }
    }

    func readable(_ source: Row, table: String, missing: Missing) throws -> Row {
        var row = source
        switch table {
        case "couple_notes", "stories":
            try readStories(table, row: &row, missing: missing)
        case "thread_messages", "reactions":
            try readChat(table, row: &row, missing: missing)
        case "media_assets":
            try readMedia(row: &row, missing: missing)
        case "daily_question_answers", "first_day_drafts", "letters", "widget_drawing_revisions":
            try readDaily(table, row: &row, missing: missing)
        case "users", "profiles", "couple_members", "latest_partner_locations", "member_status":
            try readAccount(table, row: &row, missing: missing)
        case "memories", "visits", "memory_notes", "countdowns", "call_plans", "together_list_items":
            try readPlans(table, row: &row, missing: missing)
        default:
            try readGames(table, row: &row, missing: missing)
        }
        try rejectUnknownEnvelopes(row)
        return row
    }

    private func readStories(_ table: String, row: inout Row, missing: Missing) throws {
        switch table {
        case "couple_notes":
            try own(row, "user_id")
            if row["text"] != nil {
                let field = try Field("note", id(row, "user_id"), id(row, "text_revision"))
                try text("text", field, row: &row, missing: missing)
            }
            row["text_revision"] = nil
        case "stories":
            try own(row, "author_user_id")
            if row["caption"] != nil {
                let field = try Field("story_caption", id(row, "id"), id(row, "caption_revision"))
                try text("caption", field, row: &row, missing: missing)
            }
            row["caption_revision"] = nil
        default:
            throw DataExportServiceError.integrity
        }
    }

    private func readChat(_ table: String, row: inout Row, missing: Missing) throws {
        if table == "thread_messages" {
            try own(row, "sender_user_id")
            guard row["body"] == nil else { throw DataExportServiceError.integrity }
            if let wire = row.removeValue(forKey: "sealed_body") {
                row["body"] = wire
                let field = try Field("thread_body", id(row, "id"), id(row, "body_revision"))
                try text("body", field, row: &row, missing: missing)
            }
            row["body_revision"] = nil
        } else {
            try own(row, "user_id")
            if row["emoji"] != nil {
                guard let kind = row["target_kind"] as? String else { throw DataExportServiceError.integrity }
                let field = try Field("reaction", kind + ":" + id(row, "target_id"), id(row, "emoji_revision"))
                try text("emoji", field, row: &row, missing: missing)
            }
            row["emoji_revision"] = nil
        }
    }

    private func readMedia(row: inout Row, missing: Missing) throws {
        if row["accessibility_text"] != nil {
            let object = try descriptionObject(row)
            let audience: ContentAudience = row["couple_id"] == nil ? .personal : .gated
            let field = Field("media_description", object, nil, audience: audience)
            try text("accessibility_text", field, row: &row, missing: missing)
        }
        try media.register(row: &row, missing: missing)
    }

    private func descriptionObject(_ row: Row) throws -> String {
        switch row["reserved_parent_kind"] as? String {
        case "thread_message_media", "memory_media":
            try id(row, "id")
        default:
            try id(row, "reserved_parent_id")
        }
    }

    func own(_ row: Row, _ key: String) throws {
        guard try id(row, key) == requester.encryptionID else { throw DataExportServiceError.integrity }
    }

    func id(_ row: Row, _ key: String) throws -> String {
        guard let value = row[key] as? String, let uuid = UUID(uuidString: value) else {
            throw DataExportServiceError.integrity
        }
        return uuid.encryptionID
    }

    func text(_ key: String, _ field: Field, row: inout Row, missing: Missing) throws {
        let data = try open(row[key], field: field, row: row, as: key, missing: missing)
        guard let data else {
            row[key] = nil
            return
        }
        guard let value = String(data: data, encoding: .utf8) else { throw DataExportServiceError.integrity }
        row[key] = value
    }

    func open(_ value: Any?, field: Field, row: Row, as name: String, missing: Missing) throws -> Data? {
        guard let wire = value as? String else { throw DataExportServiceError.integrity }
        let header = try encryption.inspect(wire)
        let revision = header.binding.revision
        let matches = field.revision.map { $0 == revision } ?? (UUID(uuidString: revision) != nil)
        guard header.author == requester || field.shared, header.binding.kind == field.kind,
              header.binding.object == field.object, header.binding.audience == field.audience,
              matches else {
            throw DataExportServiceError.integrity
        }
        if field.shared || (row["couple_id"] != nil && field.audience != .personal) {
            guard try id(row, "couple_id") == header.couple?.encryptionID else {
                throw DataExportServiceError.integrity
            }
        }
        return try DataExportGap.open(name, missing: missing) {
            try encryption.openForExport(wire, requester: requester)
        }
    }

    /// Unrecognized sealed fields must be reviewed before they can be added to a readable archive.
    /// In particular, never open a file descriptor as JSON because it contains a secret file key.
    func rejectUnknownEnvelopes(_ value: Any) throws {
        if let wire = value as? String {
            if wire.hasPrefix("p1."), (try? encryption.inspect(wire)) != nil {
                throw DataExportServiceError.integrity
            }
        } else if let row = value as? Row {
            for item in row.values { try rejectUnknownEnvelopes(item) }
        } else if let array = value as? [Any] {
            for item in array { try rejectUnknownEnvelopes(item) }
        }
    }
}
