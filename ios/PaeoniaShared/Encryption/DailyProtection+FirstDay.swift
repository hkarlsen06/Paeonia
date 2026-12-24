import Foundation

nonisolated extension DailyProtection {
    private static func draftBinding(version: UUID, revision: UUID) -> ContentBinding {
        ContentBinding(
            "first_day_answer", object: version.encryptionID, revision: revision.encryptionID, audience: .personal
        )
    }

    static func protectDraft(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        guard try id(args.removeValue(forKey: "p_expected_owner_id")) == identity.userID else {
            throw ContentProtectionError.wrongContext
        }
        let revision = try id(args["p_client_operation_id"])
        guard let raw = args["p_text"] as? String else { throw ContentProtectionError.malformed }
        let answer = try text(raw.trimmingCharacters(in: .whitespacesAndNewlines))
        if let instance = args["p_instance_id"] {
            guard try id(args.removeValue(forKey: "p_expected_couple_id")) == identity.coupleID else {
                throw ContentProtectionError.wrongContext
            }
            let key = try AnswerKey(id: id(args["p_answer_id"]), target: id(instance), revision: revision)
            args["p_text"] = try encryption.sealText(answer, for: key.binding("daily_text"))
            if let previous = args["p_previous_revision"] {
                let edit = try ContentBinding(
                    "first_day_edit", object: key.object,
                    revision: revision.encryptionID + ":" + id(previous).encryptionID, audience: .gated
                )
                args["p_edit_proof"] = try encryption.sealText("1", for: edit)
            }
        } else {
            let binding = try draftBinding(version: id(args["p_question_version_id"]), revision: revision)
            args["p_text"] = try encryption.sealText(answer, for: binding)
        }
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
    }

    package static func draft(_ source: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        guard var question = source["question"] as? Row else { return source }
        guard question["unreadable"] == nil else { throw ContentProtectionError.wrongContext }
        var result = source
        guard let value = try optionalString(question["answer_text"]) else { return source }
        let binding = try draftBinding(
            version: id(question["question_version_id"]), revision: id(question["answer_revision"])
        )
        do {
            question["answer_text"] = try open(
                value, binding: binding, author: encryption.requireIdentity().userID, encryption: encryption
            )
        } catch ContentProtectionError.missingKey {
            question["answer_text"] = NSNull()
            question["unreadable"] = true
        }
        result["question"] = question
        return result
    }

    /// A personal envelope, never caller-supplied plaintext, is the only source for a gift.
    static func protectGrant(_ args: inout Row, _ encryption: PaeoniaEncryption) throws {
        let identity = try encryption.requireIdentity()
        guard try id(args["p_couple_id"]) == identity.coupleID,
              try id(args["p_partner_user_id"]) == identity.partnerID,
              try id(args.removeValue(forKey: "p_expected_epoch")) == identity.epochID else {
            throw ContentProtectionError.wrongContext
        }
        let version = try id(args.removeValue(forKey: "p_question_version_id"))
        let revision = try id(args["p_answer_revision"])
        let personal = draftBinding(version: version, revision: revision)
        let answer = try open(args["p_text"], binding: personal, author: identity.userID, encryption: encryption)
        let key = try AnswerKey(id: id(args["p_answer_id"]), target: id(args["p_instance_id"]), revision: revision)
        args["p_text"] = try encryption.sealGrantText(answer, for: key.binding("daily_text"))
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
    }
}
