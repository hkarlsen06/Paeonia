import CryptoKit
import Foundation

nonisolated extension DailyProtection {
    /// A topic's stable question id survives two members proposing different instance ids.
    struct AnswerKey {
        let id: UUID
        let target: UUID
        let revision: UUID

        var object: String { id.encryptionID + ":" + target.encryptionID }

        func binding(_ kind: String) -> ContentBinding {
            ContentBinding(kind, object: object, revision: revision.encryptionID, audience: .gated)
        }
    }

    static func protectAnswer(_ arguments: inout Row, topic: Bool, _ encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        var input = try row(arguments["p_payload"])
        guard try id(input.removeValue(forKey: "expected_owner_id")) == identity.userID,
              try id(input.removeValue(forKey: "expected_couple_id")) == identity.coupleID else {
            throw ContentProtectionError.wrongContext
        }
        let allowed = [
            "answer_id", "text", "partner_choice_user_id", "option_choice",
            "media_asset_ids", "media_accessibility_text",
        ]
        guard input.keys.allSatisfy(allowed.contains), identity.partnerID != nil else {
            throw ContentProtectionError.wrongContext
        }
        let key = try AnswerKey(
            id: id(input["answer_id"]), target: id(arguments[topic ? "p_question_id" : "p_instance_id"]),
            revision: id(arguments["p_client_operation_id"])
        )
        var payload: Row = ["answer_id": key.id.encryptionID]
        if let raw = try optionalString(input["text"]) {
            let body = try text(raw.trimmingCharacters(in: .whitespacesAndNewlines))
            payload["text"] = try encryption.sealText(body, for: key.binding("daily_text"))
        }
        if let choice = try optionalString(input["partner_choice_user_id"]) {
            let selected = try member(choice, identity)
            payload["partner_choice_user_id"] = try encryption.sealText(
                selected.encryptionID, for: key.binding("daily_partner")
            )
        }
        if let option = try optionalString(input["option_choice"]) {
            try validateOption(option)
            payload["option_choice"] = try encryption.sealText(option, for: key.binding("daily_option"))
        }
        try protectMedia(input, key: key, payload: &payload, encryption)
        guard payload.count > 1, try encryption.requireIdentity() == identity else {
            throw ContentProtectionError.wrongContext
        }
        arguments["p_payload"] = payload
    }

    private static func protectMedia(
        _ input: Row, key: AnswerKey, payload: inout Row, _ encryption: PaeoniaEncryption
    ) throws {
        let ids = try mediaIDs(input["media_asset_ids"] ?? [String]())
        if !ids.isEmpty {
            payload["media_asset_ids"] = ids
            let digest = SHA256.hash(data: Data(ids.joined(separator: ":").utf8)).paeoniaHexString
            let proof = ContentBinding("daily_media", object: key.object,
                                       revision: key.revision.encryptionID + ":" + digest, audience: .gated)
            payload["media_proof"] = try encryption.sealText("1", for: proof)
        }
        if let description = try optionalString(input["media_accessibility_text"]) {
            guard ids.count == 1 else { throw ContentProtectionError.malformed }
            payload["media_accessibility_text"] = try MediaDescriptionProtection.seal(
                description, object: key.id, revision: key.revision, encryption: encryption
            )
        }
    }

    private static func mediaIDs(_ value: Any?) throws -> [String] {
        guard let raw = value as? [String], raw.count <= 10 else { throw ContentProtectionError.malformed }
        let ids = try raw.map { try id($0).encryptionID }
        guard Set(ids).count == ids.count else { throw ContentProtectionError.malformed }
        return ids
    }

    private static func validateOption(_ value: String) throws {
        guard value == "a" || value == "b" else { throw ContentProtectionError.malformed }
    }

    static func member(_ value: Any?, _ identity: EncryptionIdentity) throws -> UUID {
        let user = try id(value)
        guard user == identity.userID || user == identity.partnerID else { throw ContentProtectionError.wrongContext }
        return user
    }

    static func answerPage(
        _ page: Row, _ encryption: PaeoniaEncryption, field: String = "answer_details"
    ) throws -> Row {
        var result = page
        let details = try rows(page[field])
        guard !details.isEmpty else { return page }
        let identity = try encryption.requireIdentity()
        let answered = try Set(details.compactMap { row -> UUID? in
            guard try id(row["answer_user_id"]) == identity.userID,
                  row["can_view_answer"] as? Bool == true else { return nil }
            return try id(row["instance_id"])
        })
        result[field] = try details.map { row -> Row in
            let author = try member(row["answer_user_id"], identity)
            let own = author == identity.userID
            let instance = try id(row["instance_id"])
            guard row["unreadable"] == nil, row["is_own_answer"] as? Bool == own,
                  let visible = row["can_view_answer"] as? Bool, visible || row["legacy_withheld"] == nil else {
                throw ContentProtectionError.wrongContext
            }
            let ids = try mediaIDs(row["media_asset_ids"])
            if !visible {
                try checkHiddenAnswer(row, own: own, media: ids)
                return row
            }
            guard answered.contains(instance) else { throw ContentProtectionError.wrongContext }
            if let placeholder = try withheldAnswer(
                row, textField: "text_body", absent: ["answer_revision", "answer_topic_id"]
            ) {
                _ = try id(row["answer_id"])
                return placeholder
            }
            let key = try AnswerKey(id: id(row["answer_id"]), target: id(row["answer_topic_id"] ?? row["instance_id"]),
                                    revision: id(row["answer_revision"]))
            return try openAnswer(row, key: key, author: author, textField: "text_body", encryption, media: ids)
        }
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
        return result
    }

    private static func checkHiddenAnswer(_ row: Row, own: Bool, media: [String]) throws {
        let fields = [
            "text_body", "selected_user_id", "selected_option", "media_accessibility_text",
            "answer_revision", "answer_topic_id",
        ]
        guard !own, media.isEmpty, fields.allSatisfy({ row[$0] == nil || row[$0] is NSNull }) else {
            throw ContentProtectionError.wrongContext
        }
    }

    /// The answer opens with nothing, so every content field must already be empty.
    static func withheldAnswer(_ row: Row, textField: String, absent: [String]) throws -> Row? {
        let empty = [
            textField, "selected_user_id", "selected_option", "media_accessibility_text", "media_kind",
            "option_en", "option_nb",
        ]
        guard let output = try withheld(row, empty: empty, absent: absent + ["option_labels"]) else { return nil }
        guard try mediaIDs(row["media_asset_ids"] ?? [String]()).isEmpty,
              ["has_photo", "has_voice"].allSatisfy({ row[$0] == nil || flag(row[$0]) == false }) else {
            throw ContentProtectionError.wrongContext
        }
        return output
    }

    static func openAnswer(
        _ row: Row, key: AnswerKey, author: UUID, textField: String, _ encryption: PaeoniaEncryption,
        media: [String]? = nil
    ) throws -> Row {
        guard row["unreadable"] == nil else { throw ContentProtectionError.wrongContext }
        var read = HistoryRead()
        var output = row
        if let value = try optionalString(row[textField]) {
            output[textField] = try read.field {
                try open(value, binding: key.binding("daily_text"), author: author, encryption: encryption)
            }
        }
        if let value = try optionalString(row["selected_user_id"]) {
            output["selected_user_id"] = try read.field {
                let selected = try open(
                    value, binding: key.binding("daily_partner"), author: author, encryption: encryption
                )
                return try member(selected, encryption.requireIdentity()).encryptionID
            }
        }
        if let value = try optionalString(row["selected_option"]) {
            output["selected_option"] = try read.field {
                let option = try open(
                    value, binding: key.binding("daily_option"), author: author, encryption: encryption
                )
                try validateOption(option)
                return option
            }
        }
        if let description = try optionalString(row["media_accessibility_text"]) {
            guard media?.count == 1 else { throw ContentProtectionError.wrongContext }
            output["media_accessibility_text"] = try read.field {
                try MediaDescriptionProtection.open(description, object: key.id, author: author, encryption: encryption)
            }
        }
        return read.unavailable ? unavailableAnswer(row, textField: textField) : output
    }

    private static func unavailableAnswer(_ row: Row, textField: String) -> Row {
        var output = row
        output["unreadable"] = true
        let fields = [textField, "selected_user_id", "selected_option", "media_accessibility_text", "media_kind"]
        for field in fields where row[field] != nil { output[field] = NSNull() }
        if row["media_asset_ids"] != nil { output["media_asset_ids"] = [String]() }
        for kind in ["has_photo", "has_voice"] where row[kind] != nil {
            output[kind] = false
        }
        return output
    }
}
