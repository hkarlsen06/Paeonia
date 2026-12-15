import Foundation

/// The composer and the protected reader use the same set of card identifiers.
nonisolated enum LetterTemplateKey: String, Codable, CaseIterable, Sendable {
    case blank
    case goodMorning = "good_morning"
    case goodNight = "good_night"
    case birthday
    case anniversary
    case missYou = "miss_you"
    case goodLuck = "good_luck"
    case thankYou = "thank_you"
}

nonisolated extension DailyProtection {
    // The card key is padded to the same byte length for every template.
    private static func card(_ key: String) throws -> String {
        guard LetterTemplateKey(rawValue: key) != nil, key.utf8.count <= 16 else {
            throw ContentProtectionError.malformed
        }
        return key.padding(toLength: 16, withPad: " ", startingAt: 0)
    }

    static func protectLetter(_ args: inout Row, editing: Bool, _ encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        guard try id(args.removeValue(forKey: "p_expected_owner_id")) == identity.userID,
              try id(args.removeValue(forKey: "p_expected_couple_id")) == identity.coupleID else {
            throw ContentProtectionError.wrongContext
        }
        let object = try id(args["p_letter_id"]).encryptionID
        let revision = try id(args["p_client_operation_id"]).encryptionID
        guard let template = args["p_template_key"] as? String, let delivery = args["p_delivery_kind"] as? String,
              ["now", "at", "morning", "together"].contains(delivery) else {
            throw ContentProtectionError.malformed
        }
        let when: String
        if delivery == "at" {
            guard let value = args["p_deliver_at"] as? String, let date = PaeoniaConvexClient.parseISO8601(value) else {
                throw ContentProtectionError.malformed
            }
            when = String(Int64((date.timeIntervalSince1970 * 1_000).rounded()))
        } else {
            guard try optionalString(args["p_deliver_at"]) == nil else { throw ContentProtectionError.malformed }
            when = "-"
        }
        let asset = try optionalString(args["p_media_asset_id"]).map { try id($0).encryptionID } ?? "-"
        let intent = [object, editing ? "edit" : "send", delivery, when, asset].joined(separator: ":")
        let body = try text(args["p_body"]) // MailGateway has already applied LetterBody.trimmed.
        let padded = try card(template)
        args["p_body"] = try encryption.sealText(body, for: ContentBinding(
            "letter_body", object: object, revision: revision, audience: .gated
        ))
        args["p_template_key"] = try encryption.sealText(padded, for: ContentBinding(
            "letter_template", object: object, revision: revision, audience: .gated
        ))
        args["p_delivery_proof"] = try encryption.sealText("1", for: ContentBinding(
            "letter_delivery", object: intent, revision: revision, audience: .gated
        ))
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
    }

    static func mail(_ route: Route, _ source: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        switch route {
        case .send, .edit, .open:
            return try letter(source, encryption, expectedAuthor: route != .open, allowMissing: route == .open)
        case .olderMail:
            return try mailPage(source, encryption)
        case .mail:
            break
        default:
            throw ContentProtectionError.wrongContext
        }
        var output = source
        output["waiting"] = try rows(source["waiting"]).map { waiting in
            guard waiting["state"] as? String == "delivered" else { throw ContentProtectionError.wrongContext }
            return try letter(waiting, encryption, expectedAuthor: false)
        }
        output["received"] = try mailPage(row(source["received"]), encryption, expectedAuthor: false)
        output["sent"] = try mailPage(row(source["sent"]), encryption, expectedAuthor: true)
        return output
    }

    private static func mailPage(
        _ page: Row, _ encryption: PaeoniaEncryption, expectedAuthor: Bool? = nil
    ) throws -> Row {
        var result = page
        result["letters"] = try rows(page["letters"]).map { try letter($0, encryption, expectedAuthor: expectedAuthor) }
        return result
    }

    private static func letter(
        _ row: Row, _ encryption: PaeoniaEncryption, expectedAuthor: Bool?, allowMissing: Bool = true
    ) throws -> Row {
        let identity = try encryption.requireIdentity()
        let author = try member(row["author_user_id"], identity)
        let recipient = try member(row["recipient_user_id"], identity)
        let isAuthor = author == identity.userID
        guard row["unreadable"] == nil, author != recipient, expectedAuthor == nil || expectedAuthor == isAuthor,
              let state = row["state"] as? String, ["sealed", "delivered", "opened"].contains(state) else {
            throw ContentProtectionError.wrongContext
        }
        if !isAuthor && state != "opened" {
            let hidden = ["template_key", "body", "media_asset_id", "created_at", "content_revision"]
            guard state == "delivered", row["legacy_withheld"] == nil,
                  hidden.allSatisfy({ row[$0] == nil || row[$0] is NSNull }) else {
                throw ContentProtectionError.wrongContext
            }
            return row
        }
        if var placeholder = try withheld(row, empty: letterContent, absent: ["content_revision"]) {
            guard allowMissing else { throw ContentProtectionError.wrongContext }
            for field in letterContent { placeholder[field] = NSNull() }
            return placeholder
        }
        return try openLetter(row, author: author, encryption, allowMissing: allowMissing)
    }

    private static let letterContent = ["template_key", "body", "media_asset_id"]

    private static func openLetter(
        _ row: Row, author: UUID, _ encryption: PaeoniaEncryption, allowMissing: Bool
    ) throws -> Row {
        let object = try id(row["id"]).encryptionID
        let revision = try id(row["content_revision"]).encryptionID
        let cardBinding = ContentBinding("letter_template", object: object, revision: revision, audience: .gated)
        let bodyBinding = ContentBinding("letter_body", object: object, revision: revision, audience: .gated)
        var read = HistoryRead()
        var output = row
        output["template_key"] = try read.field {
            let padded = try open(row["template_key"], binding: cardBinding, author: author, encryption: encryption)
            let template = padded.trimmingCharacters(in: CharacterSet(charactersIn: " "))
            guard try card(template) == padded else { throw ContentProtectionError.malformed }
            return template
        }
        output["body"] = try read.field {
            try open(row["body"], binding: bodyBinding, author: author, encryption: encryption)
        }
        if read.unavailable {
            guard allowMissing else { throw ContentProtectionError.missingKey }
            output["unreadable"] = true
            for field in letterContent { output[field] = NSNull() }
        }
        return output
    }
}
