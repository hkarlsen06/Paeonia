import CryptoKit
import Foundation

/// Both HTTP and subscription rows use the same checks before they can enter a chat cache.
nonisolated enum ChatProtection {
    typealias Row = [String: Any]
    private static let sendRoutes = [
        "threads:send_thread_message": ("thread", "p_thread_id"),
        "threads:create_couple_thread_with_message": ("couple", "p_couple_id"),
        "threads:create_daily_question_thread_with_message": ("daily", "p_question_id"),
        "threads:create_story_thread_with_message": ("story", "p_story_id"),
        "threads:create_memory_thread_with_message": ("memory", "p_memory_id"),
        "threads:create_game_thread_with_message": ("game", "p_game_kind"),
        "calls:decline_call": ("call", "p_call_id"),
    ]

    static func handles(_ path: String) -> Bool {
        sendRoutes[path] != nil || [
            "threads:edit_thread_message", "threads:get_thread_messages", "threads:get_conversation_threads",
            "reactions:set_reaction", "reactions:get_reactions", "dailyQuestionChat:get_daily_question_chat",
            "gameConversations:get_game_chat_timeline",
        ].contains(path)
    }

    static func protect(path: String, arguments: inout [String: Any], encryption: PaeoniaEncryption) throws {
        if let (kind, field) = sendRoutes[path] {
            if kind == "call", arguments["p_reply"] == nil { return }
            let target = try kind == "game" ? token(arguments[field]) : id(arguments[field]).encryptionID
            try send(kind + ":" + target, replyToCall: kind == "call", arguments: &arguments, encryption: encryption)
        } else if path == "threads:edit_thread_message" {
            try edit(&arguments, encryption)
        } else if path == "reactions:set_reaction" {
            try react(&arguments, encryption)
        }
    }

    private static func send(
        _ route: String, replyToCall: Bool, arguments: inout Row, encryption: PaeoniaEncryption
    ) throws {
        let identity = try encryption.requireIdentity()
        if let couple = arguments["p_couple_id"], try id(couple) != identity.coupleID {
            throw ContentProtectionError.wrongContext
        }
        let revision = try id(arguments["p_client_operation_id"]).encryptionID
        let media = try (arguments["p_media_asset_ids"] as? [String] ?? []).map { try id($0).encryptionID }
        let field = replyToCall ? "p_reply" : "p_body"
        let text = try normalizedBody(arguments[field])
        let once = arguments["p_view_once"] as? Bool == true
        let reply = try replyRoute(arguments)
        guard media.count <= 10, Set(media).count == media.count, !text.isEmpty || !media.isEmpty,
              !once || (media.count == 1 && text.isEmpty && reply.isEmpty) else {
            throw ContentProtectionError.malformed
        }
        // Only the client needs this hint. Convex independently recovers the id from the first
        // attachment reservation. A message without attachments uses the operation id itself.
        let reserved = arguments.removeValue(forKey: "p_attachment_message_id")
        let object = try media.isEmpty ? revision : id(reserved).encryptionID
        var wire = ""
        if text.isEmpty {
            arguments[field] = NSNull()
        } else {
            wire = try encryption.sealText(text, for: ContentBinding("thread_body", object: object, revision: revision))
            arguments[field] = wire
        }
        let links = linkDigest(reply: reply, media: media, once: once)
        let context = digest([route, object, links, wire.isEmpty ? "-" : digest(wire)].joined(separator: "|"))
        let binding = ContentBinding("thread_send", object: context, revision: revision)
        arguments["p_message_auth"] = try encryption.sealText("1", for: binding)
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
    }

    static func replyRoute(_ args: Row) throws -> String {
        if let message = args["p_reply_to_message_id"] { return try "message:" + id(message).encryptionID }
        if let answer = args["p_reply_to_answer_id"] { return try "answer:" + id(answer).encryptionID }
        guard let value = args["p_reply_to_game_result_source"] else { return "" }
        guard let source = value as? Row else { throw ContentProtectionError.malformed }
        let prefix = try "game:" + token(source["kind"]) + ":"
        if let item = source["id"] { return try prefix + id(item).encryptionID }
        guard let number = source["game_number"] as? Int, number > 0 else { throw ContentProtectionError.malformed }
        return try prefix + id(source["couple_id"]).encryptionID + ":" + String(number)
    }

    private static func edit(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        let object = try id(args["p_message_id"]).encryptionID
        let revision = try id(args["p_body_revision"]).encryptionID
        let previous = try id(args["p_expected_revision"]).encryptionID
        let text = try normalizedBody(args["p_body"])
        guard !text.isEmpty, previous != revision else { throw ContentProtectionError.malformed }
        let wire = try encryption.sealText(text, for: ContentBinding("thread_body", object: object, revision: revision))
        args["p_body"] = wire
        let context = [object, previous, digest(wire)].joined(separator: ":")
        args["p_message_auth"] = try encryption.sealText(
            "1", for: ContentBinding("thread_edit", object: context, revision: revision)
        )
    }

    private static func react(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        guard let operation = args["p_operation"] as? Row else { throw ContentProtectionError.malformed }
        let object = try token(args["p_kind"]) + ":" + id(args["p_target_id"]).encryptionID
        let revision = try id(operation["p_client_operation_id"]).encryptionID
        let emoji: String
        if args["p_emoji"] is NSNull {
            emoji = ""
        } else {
            guard let raw = args["p_emoji"] as? String else { throw ContentProtectionError.malformed }
            emoji = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            try validateEmoji(emoji)
        }
        let binding = ContentBinding("reaction", object: object, revision: revision)
        args["p_emoji"] = try encryption.sealText(emoji, for: binding)
    }

    static func reveal(path: String, value: inout Any, encryption: PaeoniaEncryption) throws {
        switch path {
        case "threads:get_conversation_threads":
            guard let rows = value as? [Row] else { throw ContentProtectionError.malformed }
            value = try rows.map { row in
                guard try id(row["couple_id"]) == encryption.requireIdentity().coupleID else {
                    throw ContentProtectionError.wrongContext
                }
                let output = try body(row, prefix: "last_message_", encryption)
                return try verifiedPlacement(row, decoded: output, summary: true, encryption)
            }
        case "threads:get_thread_messages", "gameConversations:get_game_chat_timeline":
            guard var page = value as? Row, let messages = page["messages"] as? [Row] else {
                throw ContentProtectionError.malformed
            }
            page["messages"] = try messages.map { try message($0, encryption) }
            value = page
        case "reactions:get_reactions", "dailyQuestionChat:get_daily_question_chat":
            value = try reactions(value, feed: path == "reactions:get_reactions", encryption)
        default:
            // Write receipts contain identifiers only.
            break
        }
    }

    private static func reactions(_ value: Any, feed: Bool, _ encryption: PaeoniaEncryption) throws -> Row {
        guard var page = value as? Row, let rows = page["reactions"] as? [Row] else {
            throw ContentProtectionError.malformed
        }
        if feed, try id(page["couple_id"]) != encryption.requireIdentity().coupleID {
            throw ContentProtectionError.wrongContext
        }
        page["reactions"] = try rows.compactMap { row -> Row? in
            let kind = try feed ? token(row["target_kind"]) : "daily_answer"
            let target = try id(row[feed ? "target_id" : "answer_id"])
            if feed, row["emoji"] is NSNull { return row }
            if let opened = try reaction(row, kind: kind, target: target, encryption) { return opened }
            // A delta replaces an earlier cached emoji. A snapshot replaces its whole list.
            guard feed else { return nil }
            var removal = row
            removal["emoji"] = NSNull()
            return removal
        }
        return page
    }
}

nonisolated extension ChatProtection {
    private static func message(_ source: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        let row = try withoutLegacyPreview(source)
        let messageID = try id(row["message_id"])
        let sender = try id(row["sender_user_id"])
        var output = try body(row, prefix: "", encryption)
        let once = row["view_once"] is String
        guard let media = row["media"] as? [Row], let reactions = row["reactions"] as? [Row] else {
            throw ContentProtectionError.malformed
        }
        if let raw = row["media_asset_ids"] {
            guard let ids = raw as? [String], try ids.map(id) == media.map({ try id($0["media_asset_id"]) }) else {
                throw ContentProtectionError.wrongContext
            }
        }
        let attachments = try media.compactMap {
            try attachment($0, messageID: messageID, sender: sender, once: once, encryption)
        }
        let emojis = try reactions.compactMap {
            try reaction($0, kind: "thread_message", target: messageID, encryption)
        }
        if output["unreadable"] as? Bool == true || attachments.count != media.count {
            output["unreadable"] = true
            output["body"] = NSNull()
            output["media_asset_ids"] = [String]()
            output["media"] = [Row]()
            output["reactions"] = [Row]()
        } else {
            output["media"] = attachments
            output["reactions"] = emojis
        }
        return try verifiedPlacement(row, decoded: output, summary: false, encryption)
    }

    private static func withheldMessage(
        _ row: Row, prefix: String, _ encryption: PaeoniaEncryption
    ) throws -> Row {
        let field = prefix + "body"
        let sender = try id(row[prefix + "sender_user_id"])
        let identity = try encryption.requireIdentity()
        guard let marker = row["legacy_withheld"] as? NSNumber,
              CFGetTypeID(marker) == CFBooleanGetTypeID(), marker.boolValue,
              sender == identity.userID || sender == identity.partnerID,
              row[field] is NSNull, row[field + "_revision"] == nil, row[prefix + "auth"] == nil else {
            throw ContentProtectionError.wrongContext
        }
        if prefix.isEmpty {
            guard (row["media_asset_ids"] as? [String])?.isEmpty == true,
                  (row["media"] as? [Row])?.isEmpty == true, (row["reactions"] as? [Row])?.isEmpty == true,
                  row["message_auth"] == nil else { throw ContentProtectionError.wrongContext }
        }
        var placeholder = row
        placeholder["legacy_withheld"] = nil
        placeholder[prefix + "unreadable"] = true
        return placeholder
    }

    private static func body(_ row: Row, prefix: String, _ encryption: PaeoniaEncryption) throws -> Row {
        let field = prefix + "body"
        guard row[prefix + "unreadable"] == nil else { throw ContentProtectionError.wrongContext }
        if row["legacy_withheld"] != nil {
            return try withheldMessage(row, prefix: prefix, encryption)
        }
        guard let wire = row[field] as? String else {
            guard row[field] is NSNull, row[field + "_revision"] == nil else { throw ContentProtectionError.malformed }
            return row
        }
        let author = try id(row[prefix + "sender_user_id"])
        let object = try id(row[prefix.isEmpty ? "message_id" : "last_message_id"])
        let revision = try id(row[field + "_revision"])
        let binding = ContentBinding("thread_body", object: object.encryptionID, revision: revision.encryptionID)
        guard wire.utf8.count <= 24_000 else { throw ContentProtectionError.malformed }
        var output = row
        do {
            let text = try encryption.openText(wire, for: binding, author: author)
            guard !text.isEmpty, try normalizedBody(text) == text else { throw ContentProtectionError.malformed }
            output[field] = text
        } catch ContentProtectionError.missingKey {
            output[field] = NSNull()
            output[prefix + "unreadable"] = true
        }
        return output
    }

    private static func attachment(
        _ row: Row, messageID: UUID, sender: UUID, once: Bool, _ encryption: PaeoniaEncryption
    ) throws -> Row? {
        let assetID = try id(row["media_asset_id"])
        var output = row
        if once {
            guard row["encrypted_media"] == nil, row["accessibility_text"] is NSNull else {
                throw ContentProtectionError.wrongContext
            }
            return output
        }
        guard let encoded = output.removeValue(forKey: "encrypted_media") as? Row else {
            throw ContentProtectionError.malformed
        }
        let data = try JSONSerialization.data(withJSONObject: encoded)
        let reference = try JSONDecoder().decode(EncryptedMediaReference.self, from: data)
        let item = reference.item
        guard item.id == assetID, item.parentID == messageID, item.ownerUserID == sender,
              item.mediaType == row["media_type"] as? String,
              item.purpose == (item.mediaType == "voice" ? "voice_note" : "thread_media") else {
            throw ContentProtectionError.wrongContext
        }
        return try openAttachment(output, reference: reference, encryption: encryption)
    }

    private static func openAttachment(
        _ row: Row, reference: EncryptedMediaReference, encryption: PaeoniaEncryption
    ) throws -> Row? {
        var output = row
        let metadata: EncryptedMediaMetadata?
        do {
            metadata = try EncryptedMedia.metadata(reference: reference, encryption: encryption)
        } catch ContentProtectionError.missingKey {
            metadata = nil
        }
        // The descriptor and description have separate grants. Check both signatures.
        if let raw = row["accessibility_text"], !(raw is NSNull) {
            guard let description = raw as? String else { throw ContentProtectionError.malformed }
            do {
                output["accessibility_text"] = try MediaDescriptionProtection.open(
                    description, object: reference.item.id, author: reference.item.ownerUserID, encryption: encryption
                )
            } catch ContentProtectionError.missingKey {
                return nil
            }
        }
        guard let metadata else { return nil }
        output["mime_type"] = metadata.mimeType
        output["width"] = metadata.width
        output["height"] = metadata.height
        output["duration_ms"] = metadata.durationMs
        return output
    }

    private static func reaction(
        _ row: Row, kind: String, target: UUID, _ encryption: PaeoniaEncryption
    ) throws -> Row? {
        guard let wire = row["emoji"] as? String, wire.utf8.count <= 1_200 else {
            throw ContentProtectionError.malformed
        }
        let revision = try id(row["emoji_revision"])
        let author = try id(row["user_id"])
        let object = kind + ":" + target.encryptionID
        let binding = ContentBinding("reaction", object: object, revision: revision.encryptionID)
        let emoji: String
        do {
            emoji = try encryption.openText(wire, for: binding, author: author)
        } catch ContentProtectionError.missingKey {
            return nil
        }
        try validateEmoji(emoji)
        var output = row
        output["emoji"] = emoji
        return output
    }

    private static func validateEmoji(_ emoji: String) throws {
        let pictograph = #"[\p{Extended_Pictographic}\p{Regional_Indicator}]"#
        guard emoji.utf16.count <= 32, emoji.count == 1,
              emoji.range(of: pictograph, options: .regularExpression) != nil,
              emoji.range(of: #"^[\p{Extended_Pictographic}\p{Emoji_Component}]+$"#, options: .regularExpression) != nil
        else { throw ContentProtectionError.malformed }
    }

    private static func normalizedBody(_ value: Any?) throws -> String {
        guard let text = value as? String else { throw ContentProtectionError.malformed }
        let normalized = text.trimmingCharacters(in: CharacterSet(charactersIn: " "))
        guard normalized.unicodeScalars.count <= 4_000 else { throw ContentProtectionError.malformed }
        return normalized
    }

    static func digest(_ value: String) -> String {
        SHA256.hash(data: Data(value.utf8)).paeoniaHexString
    }

    static func id(_ value: Any?) throws -> UUID {
        guard let raw = value as? String, let id = UUID(uuidString: raw) else { throw ContentProtectionError.malformed }
        return id
    }

    private static func token(_ value: Any?) throws -> String {
        guard let raw = value as? String, !raw.isEmpty, !raw.contains("|"), !raw.contains(":") else {
            throw ContentProtectionError.malformed
        }
        return raw
    }
}
