import Foundation

/// The server chooses a thread ID for the first message. Until that ID
/// exists the sender can sign only the destination (question, game, etc.).
/// The app checks that value against the chat the user actually opened.
nonisolated extension ChatProtection {
    static func linkDigest(reply: String, media: [String], once: Bool) -> String {
        digest([reply, media.joined(separator: ","), once ? "1" : "0"].joined(separator: "|"))
    }

    /// Historical unopened photos cannot be migrated. Strip the gate's
    /// opaque file ID before creating an unavailable (non-actionable) row.
    static func withoutLegacyPreview(_ row: Row) throws -> Row {
        guard row["legacy_withheld"] != nil, row["view_once"] as? String == "unopened",
              let media = row["media"] as? [Row], let item = media.first else { return row }
        let empty = ["mime_type", "accessibility_text", "width", "height", "duration_ms"]
        guard media.count == 1, item["encrypted_media"] == nil,
              empty.allSatisfy({ item[$0] is NSNull }),
              let asset = item["media_asset_id"] as? String, UUID(uuidString: asset) != nil,
              (row["media_asset_ids"] as? [String]) == [asset] else {
            throw ContentProtectionError.wrongContext
        }
        var hidden = row
        hidden["media"] = [Row]()
        hidden["media_asset_ids"] = [String]()
        return hidden
    }

    static func verifiedPlacement(
        _ row: Row, decoded: Row, summary: Bool, _ encryption: PaeoniaEncryption
    ) throws -> Row {
        let field = summary ? "last_message_auth" : "message_auth"
        var output = decoded
        output[field] = nil
        output["verified_operation_id"] = nil
        output["verified_route"] = nil
        output["verified_import"] = nil
        let wire = row[summary ? "last_message_body" : "body"] as? String
        guard let value = row[field] else {
            try requireHistoricalOrEmpty(row, wire: wire, summary: summary)
            if !summary, wire != nil { output["verified_import"] = true }
            return output
        }
        let author = try id(row[summary ? "last_message_sender_user_id" : "sender_user_id"])
        let message = try id(row[summary ? "last_message_id" : "message_id"])
        let placement = try Placement(value)
        try placement.verify(message, author: author, wire: wire, encryption)
        let destination = try placement.destination(in: row)
        if summary {
            try destination.checkSummary(row)
        } else {
            try destination.checkLinks(row, digest: placement.links)
            output["verified_route"] = placement.route
            if try encryption.requireIdentity().userID == author {
                output["verified_operation_id"] = placement.operation.encryptionID
            }
        }
        return output
    }

    /// Imported messages had no signed routing information at send time.
    /// Only a cryptographically marked import can take this path. A call,
    /// tombstone or a consumed one-time photo carries no authored payload.
    private static func requireHistoricalOrEmpty(_ row: Row, wire: String?, summary: Bool) throws {
        if let wire, try !ContentCipher.inspect(wire).imported { throw ContentProtectionError.wrongContext }
        guard !summary, let media = row["media"] as? [Row] else { return }
        for attachment in media {
            guard let reference = attachment["encrypted_media"] as? Row,
                  let descriptor = reference["encrypted_descriptor"] as? String,
                  try ContentCipher.inspect(descriptor).imported else { throw ContentProtectionError.wrongContext }
        }
    }

    private nonisolated struct Placement {
        let route: String
        let links: String
        let original: String
        let proof: ContentCipher
        let operation: UUID

        init(_ raw: Any) throws {
            guard let fields = raw as? Row, let route = fields["route"] as? String,
                  route.utf8.count <= 96, let links = fields["links"] as? String, links.utf8.count == 64,
                  let original = fields["original"] as? String, original == "-" || original.utf8.count == 64,
                  let encoded = fields["proof"] as? String, encoded.utf8.count <= 1_200 else {
                throw ContentProtectionError.malformed
            }
            self.route = route
            self.links = links
            self.original = original
            proof = try ContentCipher(encoded)
            operation = try ChatProtection.id(proof.header.binding.revision)
        }

        func verify(
            _ message: UUID, author: UUID, wire: String?, _ encryption: PaeoniaEncryption
        ) throws {
            let context = [route, message.encryptionID, links, original].joined(separator: "|")
            try encryption.verifyChatSend(proof, object: ChatProtection.digest(context), author: author)
            guard (wire == nil) == (original == "-") else { throw ContentProtectionError.wrongContext }
            guard let wire else { return }
            let body = try ContentCipher.inspect(wire)
            guard !body.imported, body.couple == proof.header.couple else { throw ContentProtectionError.wrongContext }
            if body.binding.revision == operation.encryptionID {
                guard body.device == proof.header.device, body.epoch == proof.header.epoch,
                      ChatProtection.digest(wire) == original else { throw ContentProtectionError.wrongContext }
            }
        }

        func destination(in row: Row) throws -> Destination {
            let parts = route.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, !parts[1].isEmpty else { throw ContentProtectionError.wrongContext }
            let kind = String(parts[0]), target = String(parts[1])
            if kind != "game" {
                let item = try ChatProtection.id(target)
                if kind == "thread", try item != ChatProtection.id(row["thread_id"]) {
                    throw ContentProtectionError.wrongContext
                }
                if kind == "couple", item != proof.header.couple { throw ContentProtectionError.wrongContext }
            }
            return Destination(kind: kind, target: target)
        }
    }

    private nonisolated struct Destination {
        let kind: String
        let target: String

        func checkSummary(_ row: Row) throws {
            guard let chat = row["kind"] as? String else { throw ContentProtectionError.wrongContext }
            switch kind {
            case "thread": return
            case "game" where chat == "game" && row["game_kind"] as? String == target: return
            case "call", "couple":
                guard chat == "couple" else { throw ContentProtectionError.wrongContext }
            case "daily" where chat == "daily_question", "story" where chat == "story", "memory" where chat == "memory":
                let field = kind == "daily" ? "daily_question_id" : kind + "_id"
                guard try ChatProtection.id(row[field]).encryptionID == target else {
                    throw ContentProtectionError.wrongContext
                }
            default: throw ContentProtectionError.wrongContext
            }
        }

        func checkLinks(_ row: Row, digest: String) throws {
            let fields = ["reply_to_message_id", "reply_to_answer_id", "reply_to_game_result_source"]
            var args = Row()
            for field in fields {
                if let value = row[field], !(value is NSNull) { args["p_" + field] = value }
            }
            guard args.count <= 1 else { throw ContentProtectionError.wrongContext }
            var reply = try ChatProtection.replyRoute(args)
            if kind == "call" {
                // The call may not have produced a visible row to quote.
                guard reply.isEmpty || reply == "message:" + target else { throw ContentProtectionError.wrongContext }
                reply = ""
            }
            let once = row["view_once"] is String || row["saved_by_user_id"] is String
            let media = try mediaIDs(row)
            guard ChatProtection.linkDigest(reply: reply, media: media, once: once) == digest else {
                throw ContentProtectionError.wrongContext
            }
        }

        private func mediaIDs(_ row: Row) throws -> [String] {
            let attachments = row["media"] as? [Row] ?? []
            let visible = try attachments.map { try ChatProtection.id($0["media_asset_id"]).encryptionID }
            // Moderation can hide an attachment. The projection preserves
            // its slot so the original ordered set can still be checked.
            guard let states = row["media_states"] as? [Row] else { return visible }
            let submitted = try states.map { try ChatProtection.id($0["media_asset_id"]).encryptionID }
            let included = Set(visible)
            guard submitted.count <= 10, submitted.filter(included.contains) == visible else {
                throw ContentProtectionError.wrongContext
            }
            return submitted
        }
    }
}
