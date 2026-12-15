import Foundation

nonisolated enum StoryProtection {
    private typealias Row = [String: Any]

    static func handles(_ path: String) -> Bool {
        ["stories:set_note", "stories:post_story", "stories:get_stories"].contains(path)
    }

    static func protect(path: String, arguments: inout [String: Any], encryption: PaeoniaEncryption) throws {
        if path == "stories:get_stories" { return }
        let author = try encryption.requireIdentity().userID
        let isNote = path == "stories:set_note"
        let field = isNote ? "p_text" : "p_caption"
        guard let input = arguments[field], !(input is NSNull) else { return }
        let object = try isNote ? author : id(arguments, "p_story_id")
        let revision = try id(arguments, "p_client_operation_id")
        let binding = ContentBinding(
            isNote ? "note" : "story_caption", object: object.encryptionID, revision: revision.encryptionID
        )
        guard let raw = input as? String else { throw ContentProtectionError.malformed }
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty {
            arguments[field] = NSNull()
            return
        }
        try validate(text, note: isNote)
        arguments[field] = try encryption.sealText(text, for: binding)
    }

    /// A write's answer fails on any row that does not verify. A feed page keeps going: each
    /// story or note that does not verify comes back as an unreadable placeholder that holds
    /// none of its text or media details, so the other rows still show and the old copy goes.
    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        guard var row = value as? Row else { throw ContentProtectionError.malformed }
        switch path {
        case "stories:set_note": value = try note(row, encryption)
        case "stories:post_story": value = try story(row, encryption)
        case "stories:get_stories":
            guard try id(row, "couple_id") == encryption.requireIdentity().coupleID,
                  let notes = row["notes"] as? [Row], let stories = row["stories"] as? [Row] else {
                throw ContentProtectionError.wrongContext
            }
            // A server that sends two notes for one person chooses which shows. Neither does.
            let authors = notes.compactMap { $0["user_id"] as? String }.map { $0.lowercased() }
            let repeated = Set(authors.filter { author in authors.count { $0 == author } > 1 })
            row["notes"] = try notes.compactMap { note in
                try isolated(note, placeholder: unreadableNote) { row in
                    guard !repeated.contains((row["user_id"] as? String)?.lowercased() ?? "") else {
                        throw ContentProtectionError.conflictingRevision
                    }
                    return try self.note(row, encryption)
                }
            }
            row["stories"] = try stories.compactMap { story in
                try isolated(story, placeholder: unreadableStory) { try self.story($0, encryption, readingFeed: true) }
            }
            value = row
        default: throw ContentProtectionError.wrongContext
        }
    }

    /// Opens one feed row. A locked or replaced session still fails the page, so the feed reads
    /// it again with keys instead of keeping placeholders for rows that would open. Nil drops a
    /// row too malformed to name.
    private static func isolated(_ row: Row, placeholder: (Row) -> Row?, _ open: (Row) throws -> Row) throws -> Row? {
        do {
            return try open(row)
        } catch let error as ContentProtectionError where error == .locked || error == .revoked {
            throw error
        } catch {
            return placeholder(row)
        }
    }

    private static func unreadableStory(_ row: Row) -> Row? {
        guard (try? [id(row, "id"), id(row, "author_user_id"), id(row, "media_asset_id")]) != nil,
              row["created_at"] is String, row["updated_at"] is String else { return nil }
        var output: Row = ["unreadable": true]
        for field in ["id", "author_user_id", "media_asset_id", "created_at", "updated_at", "seen_at", "deleted_at"] {
            output[field] = row[field] as? String ?? NSNull()
        }
        for field in ["caption", "accessibility_text", "media_type", "mime_type", "width", "height", "duration_ms"] {
            output[field] = NSNull()
        }
        return output
    }

    private static func unreadableNote(_ row: Row) -> Row? {
        guard (try? id(row, "user_id")) != nil, let created = row["created_at"] as? String else { return nil }
        return ["user_id": row["user_id"] as Any, "created_at": created, "text": "", "unreadable": true]
    }

    /// Only this person or their partner writes the couple's notes and stories.
    private static func member(_ row: Row, _ field: String, _ encryption: PaeoniaEncryption) throws -> UUID {
        let author = try id(row, field)
        let identity = try encryption.requireIdentity()
        guard author == identity.userID || author == identity.partnerID else {
            throw ContentProtectionError.wrongContext
        }
        return author
    }

    private static func note(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let author = try member(row, "user_id", encryption)
        let revision = try id(row, "text_revision")
        let binding = ContentBinding("note", object: author.encryptionID, revision: revision.encryptionID)
        guard let encrypted = row["text"] as? String else { throw ContentProtectionError.malformed }
        let text = try encryption.openText(encrypted, for: binding, author: author)
        try validate(text, note: true)
        var output = row
        output["text"] = text
        return output
    }

    private static func story(_ row: Row, _ encryption: PaeoniaEncryption, readingFeed: Bool = false) throws -> Row {
        let author = try member(row, "author_user_id", encryption)
        let storyID = try id(row, "id")
        var output = row
        if let deleted = row["deleted_at"], !(deleted is NSNull) {
            // A deleted story only tells the phone to drop it.
            output["caption"] = NSNull()
            output["accessibility_text"] = NSNull()
            output["caption_revision"] = nil
            output["encrypted_media"] = nil
            return output
        }
        try revealMedia(in: &output, storyID: storyID, author: author, encryption: encryption)
        if let encrypted = try optionalText(row, "caption") {
            let revision = try id(row, "caption_revision")
            let binding = ContentBinding("story_caption", object: storyID.encryptionID, revision: revision.encryptionID)
            let caption = try encryption.openText(encrypted, for: binding, author: author)
            try validate(caption, note: false)
            output["caption"] = caption
        }
        if let description = try optionalText(row, "accessibility_text") {
            do {
                output["accessibility_text"] = try MediaDescriptionProtection.open(
                    description, object: storyID, author: author, encryption: encryption
                )
            } catch ContentProtectionError.missingKey where readingFeed {
                // The file and caption have their own verified shared wraps.
                // The optional description can require a separate history grant.
                output["accessibility_text"] = NSNull()
            }
        }
        return output
    }

    private static func revealMedia(
        in row: inout Row, storyID: UUID, author: UUID, encryption: PaeoniaEncryption
    ) throws {
        // A live story's file shows only through its signed reference.
        guard let media = row["encrypted_media"], !(media is NSNull) else { throw ContentProtectionError.malformed }
        let reference = try JSONDecoder().decode(
            EncryptedMediaReference.self, from: JSONSerialization.data(withJSONObject: media)
        )
        guard reference.item.ownerUserID == author, reference.item.parentID == storyID,
              reference.item.id == (try id(row, "media_asset_id")), reference.item.purpose == "story_photo",
              reference.item.mediaType == row["media_type"] as? String else {
            throw ContentProtectionError.wrongContext
        }
        let metadata = try EncryptedMedia.metadata(reference: reference, encryption: encryption)
        row["width"] = metadata.width
        row["height"] = metadata.height
        row["duration_ms"] = metadata.durationMs
        row["mime_type"] = metadata.mimeType
    }

    private static func optionalText(_ row: Row, _ field: String) throws -> String? {
        guard let value = row[field], !(value is NSNull) else { return nil }
        guard let text = value as? String else { throw ContentProtectionError.malformed }
        return text
    }

    private static func validate(_ text: String, note: Bool) throws {
        guard !text.isEmpty, text.count <= (note ? 60 : 100), text.unicodeScalars.count <= (note ? 120 : 200) else {
            throw ContentProtectionError.malformed
        }
    }

    private static func id(_ row: Row, _ field: String) throws -> UUID {
        guard let string = row[field] as? String, let id = UUID(uuidString: string) else {
            throw ContentProtectionError.malformed
        }
        return id
    }
}
