import Foundation

nonisolated extension DailyProtection {
    static func preview(_ route: Route, _ value: Any, _ encryption: PaeoniaEncryption) throws -> Any {
        switch route {
        case .favorites:
            return try rows(value).map { try favorite($0, encryption) }
        case .lookBack:
            var result = try row(value)
            if let item = result["item"], !(item is NSNull) {
                result["item"] = try moment(row(item), encryption)
            }
            return result
        case .recap:
            return try rows(value).map { try moment($0, encryption) }
        default:
            throw ContentProtectionError.wrongContext
        }
    }

    /// The server supplies both public labels. Only the device can resolve the selected option.
    private static func favorite(_ row: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        guard row["kind"] as? String == "daily_answer" else { return row }
        let summary = try self.row(row["summary"])
        let author = try member(summary["author_user_id"], encryption.requireIdentity())
        let answer = try id(row["target_id"])
        var opened: Row
        if let placeholder = try withheldAnswer(
            summary, textField: "answer_text", absent: ["answer_revision", "answer_topic_id", "instance_id"]
        ) {
            opened = placeholder
        } else {
            let key = try AnswerKey(
                id: answer, target: id(summary["answer_topic_id"] ?? summary["instance_id"]),
                revision: id(summary["answer_revision"])
            )
            opened = try openAnswer(summary, key: key, author: author, textField: "answer_text", encryption)
        }
        guard try optionalString(summary["option_en"]) == nil, try optionalString(summary["option_nb"]) == nil else {
            throw ContentProtectionError.wrongContext
        }
        let choices = opened.removeValue(forKey: "option_labels")
        if let option = opened.removeValue(forKey: "selected_option") as? String {
            let labels = try self.row(choices)
            for language in ["en", "nb"] {
                opened["option_" + language] = labels["option_" + option + "_" + language] ?? NSNull()
            }
        }
        var output = row
        output["summary"] = opened
        return output
    }

    /// Look Back and anniversary recaps have the same two-answer projection.
    private static func moment(_ item: Row, _ encryption: PaeoniaEncryption) throws -> Row {
        guard item["kind"] as? String == "question" else { return item }
        var question = try row(item["question"])
        let target = try id(question["instance_id"])
        let identity = try encryption.requireIdentity()
        for field in ["own_answer", "partner_answer"] {
            let summary = try row(question[field])
            let author = try id(summary["user_id"])
            guard author == (field == "own_answer" ? identity.userID : identity.partnerID) else {
                throw ContentProtectionError.wrongContext
            }
            // An older summary has no answer id.
            if let placeholder = try withheldAnswer(summary, textField: "text", absent: ["answer_revision"]) {
                _ = try summary["answer_id"].map { try id($0) }
                question[field] = placeholder
                continue
            }
            let key = try AnswerKey(
                id: id(summary["answer_id"]), target: target, revision: id(summary["answer_revision"])
            )
            var opened = try openAnswer(summary, key: key, author: author, textField: "text", encryption)
            if let text = opened["text"] as? String {
                opened["text"] = String(text.unicodeScalars.prefix(200))
            }
            question[field] = opened
        }
        var result = item
        result["question"] = question
        return result
    }
}
