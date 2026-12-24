import Foundation

nonisolated struct DailyChallengeTodayRequest: Encodable {
    let dayKey: String

    enum CodingKeys: String, CodingKey {
        case dayKey = "p_day_key"
    }
}

/// The live feed sends the same argument, so the server can answer both from one run.
nonisolated struct DailyChallengeDayRequest: Encodable {
    let coupleDayID: String

    enum CodingKeys: String, CodingKey {
        case coupleDayID = "p_couple_day_id"
    }
}

/// One page of `daily:get_daily_questions_history` or `daily:get_daily_answer_history_details`.
nonisolated struct DailyHistoryPageRequest: Encodable {
    /// The `next_before` of the page before, as the server sent it. Nil for the newest page.
    let before: String?

    enum CodingKeys: String, CodingKey {
        case before = "p_before"
    }
}

nonisolated struct DailyHistoryPage<Row: Decodable & Sendable>: Decodable, Sendable {
    let rows: [Row]
    let nextBefore: String?

    enum CodingKeys: String, CodingKey {
        case rows
        case nextBefore = "next_before"
    }
}

nonisolated struct DailyChallengeClientOperationRequest: Encodable {
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(operation: SyncClientOperation) {
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}

nonisolated struct SubmitDailyAnswerRequest: Encodable {
    let instanceID: UUID
    let payload: DailyAnswerPayloadBody
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(instanceID: UUID, answerID: UUID, payload: DailyAnswerPayload, operation: SyncClientOperation) {
        self.instanceID = instanceID
        self.payload = DailyAnswerPayloadBody(answerID: answerID, payload: payload)
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case instanceID = "p_instance_id"
        case payload = "p_payload"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}

/// `topics:submit_topic_answer`: the daily answer request plus the question it answers.
nonisolated struct SubmitTopicAnswerRequest: Encodable {
    let questionID: UUID
    let instanceID: UUID
    let payload: DailyAnswerPayloadBody
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(
        questionID: UUID,
        instanceID: UUID,
        answerID: UUID,
        payload: DailyAnswerPayload,
        operation: SyncClientOperation
    ) {
        self.questionID = questionID
        self.instanceID = instanceID
        self.payload = DailyAnswerPayloadBody(answerID: answerID, payload: payload)
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case questionID = "p_question_id"
        case instanceID = "p_instance_id"
        case payload = "p_payload"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}

nonisolated struct SubmitTopicAnswerResult: Decodable {
    let answerID: UUID
    let instanceID: UUID

    enum CodingKeys: String, CodingKey {
        case answerID = "answer_id"
        case instanceID = "instance_id"
    }
}

/// DailyProtection checks the intended account and couple before sealing the answer.
nonisolated struct DailyAnswerPayloadBody: Encodable {
    let answerID: UUID
    let payload: DailyAnswerPayload

    enum CodingKeys: String, CodingKey {
        case answerID = "answer_id"
        case expectedOwnerID = "expected_owner_id"
        case expectedCoupleID = "expected_couple_id"
        case text
        case partnerChoiceUserID = "partner_choice_user_id"
        case mediaAssetIDs = "media_asset_ids"
        case mediaAccessibilityText = "media_accessibility_text"
        case optionChoice = "option_choice"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(answerID, forKey: .answerID)
        try container.encodeIfPresent(payload.destination?.ownerID, forKey: .expectedOwnerID)
        try container.encodeIfPresent(payload.destination?.coupleID, forKey: .expectedCoupleID)
        // Any combination the backend allows: a text body, a partner pick, and/or
        // media ids — only the parts that are present are sent.
        try container.encodeIfPresent(payload.mediaAccessibilityText, forKey: .mediaAccessibilityText)
        if let text = payload.text {
            try container.encode(text, forKey: .text)
        }
        if let userID = payload.partnerChoiceUserID {
            try container.encode(userID, forKey: .partnerChoiceUserID)
        }
        if !payload.mediaAssetIDs.isEmpty {
            try container.encode(payload.mediaAssetIDs, forKey: .mediaAssetIDs)
        }
        if let option = payload.optionChoice {
            try container.encode(option, forKey: .optionChoice)
        }
    }
}

nonisolated struct ShuffleDailyQuestionRequest: Encodable {
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date

    init(operation: SyncClientOperation) {
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
    }

    enum CodingKeys: String, CodingKey {
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
    }
}

/// `daily:set_daily_draft`: whether this phone has unsent work on a daily question.
nonisolated struct SetDailyDraftRequest: Encodable {
    let instanceID: UUID
    let hasDraft: Bool

    enum CodingKeys: String, CodingKey {
        case instanceID = "p_instance_id"
        case hasDraft = "p_has_draft"
    }
}
