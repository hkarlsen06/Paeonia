import Foundation

nonisolated struct EditThreadMessageRequest: Encodable, Sendable {
    let messageID: UUID
    let body: String
    let expectedRevision: UUID
    let bodyRevision = UUID()
    /// Local only. An edit belongs to the account and keys that opened the composer.
    let identity: EncryptionIdentity?

    enum CodingKeys: String, CodingKey {
        case messageID = "p_message_id"
        case body = "p_body"
        case expectedRevision = "p_expected_revision"
        case bodyRevision = "p_body_revision"
    }
}

nonisolated struct DeleteThreadMessageRequest: Encodable {
    let messageID: UUID
    let operation: ClientOperationFields

    enum CodingKeys: String, CodingKey {
        case messageID = "p_message_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(messageID, forKey: .messageID)
        try operation.encode(to: encoder)
    }
}

nonisolated struct ActOnViewOnceMessageRequest: Encodable {
    let messageID: UUID
    let action: ThreadChatViewOnceAction
    let operation: ClientOperationFields

    enum CodingKeys: String, CodingKey {
        case messageID = "p_message_id"
        case action = "p_action"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(messageID, forKey: .messageID)
        try container.encode(action, forKey: .action)
        try operation.encode(to: encoder)
    }
}

/// `set_chat_typing` and `set_chat_open`: one flag about this person in one chat.
nonisolated struct ChatPresenceRequest: Encodable {
    enum Flag {
        case typing(Bool)
        case open(Bool)
    }

    let coupleID: UUID
    let subject: ThreadChatSubject
    let flag: Flag
    enum CodingKeys: String, CodingKey {
        case coupleID = "p_couple_id"
        case subjectKind = "p_subject_kind"
        case subjectID = "p_subject_id"
        case isTyping = "p_is_typing"
        case isOpen = "p_is_open"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(coupleID, forKey: .coupleID)
        try container.encode(subject.kind.rawValue, forKey: .subjectKind)
        if let subjectID = subject.serverID { try container.encode(subjectID, forKey: .subjectID) }
        switch flag {
        case let .typing(isTyping): try container.encode(isTyping, forKey: .isTyping)
        case let .open(isOpen): try container.encode(isOpen, forKey: .isOpen)
        }
    }
}

nonisolated struct MarkThreadReadRequest: Encodable {
    let threadID: UUID
    let messageID: UUID
    enum CodingKeys: String, CodingKey {
        case threadID = "p_thread_id"
        case messageID = "p_message_id"
    }
}

nonisolated struct MarkAnswerSeenRequest: Encodable {
    let instanceID: UUID
    enum CodingKeys: String, CodingKey {
        case instanceID = "p_instance_id"
    }
}

nonisolated struct ThreadMessagesRequest: Encodable {
    let threadID: UUID
    var limit = ThreadChatMessage.pageSize
    /// Reads the page of messages before this one. Without it, the newest page.
    var before: ThreadChatMessageCursor?
    /// Asks for the newest page with the arguments `ThreadChatLiveWindowTransport` reads it with, so
    /// that the server answers both from one result.
    var sharesResultWithLiveChat = false
    /// Names every message of the page, and sends only this many of the newest in full.
    var newest: Int?
    /// Reads these messages instead of a page, each with its digest.
    var messageIDs: [UUID]?

    enum CodingKeys: String, CodingKey {
        case threadID = "p_thread_id"
        case limit = "p_limit"
        case newest = "p_newest"
        case messageIDs = "p_message_ids"
        case beforeCreatedAt = "p_before_created_at"
        case beforeMessageID = "p_before_message_id"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(threadID, forKey: .threadID)
        try container.encode(limit, forKey: .limit)
        try container.encodeIfPresent(sharesResultWithLiveChat ? limit : newest, forKey: .newest)
        try container.encodeIfPresent(messageIDs, forKey: .messageIDs)
        try container.encodeIfPresent(before?.createdAt, forKey: .beforeCreatedAt)
        try container.encodeIfPresent(before?.messageID, forKey: .beforeMessageID)
    }
}

/// Starts the chat of a question, a memory, a story, a game or the couple with its first message. Each kind has
/// its own server function (`ThreadChatSubject.Kind.createThreadFunction`) and names its
/// subject with its own argument.
nonisolated struct CreateThreadMessageRequest: Encodable {
    /// The couple the message was written in. The server refuses it if the user has since
    /// left that couple, instead of posting it to whichever couple they are in now. A memory
    /// and a story belong to one couple already, so their chats leave it out.
    let coupleID: UUID
    let subject: ThreadChatSubject
    let body: String
    let attachmentMessageID: UUID?
    let mediaAssetIDs: [UUID]
    /// Left out of the request when nil.
    let replyToAnswerID: UUID?
    let replyToGameResultSource: GameConversationSource?
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date
    /// Sent only for a view-once photo or video.
    let viewOnce: Bool

    init(
        payload: CreateChatThreadPayload,
        mediaAssetIDs: [UUID],
        operation: SyncClientOperation
    ) {
        coupleID = payload.coupleID
        subject = payload.subject
        body = payload.body
        attachmentMessageID = payload.voice?.messageID ?? payload.attachments?.messageID
        self.mediaAssetIDs = mediaAssetIDs
        replyToAnswerID = payload.replyToAnswerID
        replyToGameResultSource = payload.replyToGameResultSource
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
        viewOnce = payload.viewOnce
    }

    enum CodingKeys: String, CodingKey {
        case coupleID = "p_couple_id"
        case questionID = "p_question_id"
        case memoryID = "p_memory_id"
        case storyID = "p_story_id"
        case gameKind = "p_game_kind"
        case body = "p_body"
        case attachmentMessageID = "p_attachment_message_id"
        case mediaAssetIDs = "p_media_asset_ids"
        case replyToAnswerID = "p_reply_to_answer_id"
        case replyToGameResultSource = "p_reply_to_game_result_source"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
        case viewOnce = "p_view_once"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch subject {
        case .question:
            try container.encode(coupleID, forKey: .coupleID)
            try container.encode(subject.id, forKey: .questionID)
            try container.encodeIfPresent(replyToAnswerID, forKey: .replyToAnswerID)
        case .memory:
            try container.encode(subject.id, forKey: .memoryID)
        case .story:
            try container.encode(subject.id, forKey: .storyID)
        case let .game(source):
            try container.encode(coupleID, forKey: .coupleID)
            try container.encode(source.kind, forKey: .gameKind)
            try container.encodeIfPresent(replyToGameResultSource, forKey: .replyToGameResultSource)
        case .couple:
            try container.encode(coupleID, forKey: .coupleID)
        }
        try container.encode(body, forKey: .body)
        try container.encodeIfPresent(attachmentMessageID, forKey: .attachmentMessageID)
        try container.encode(mediaAssetIDs, forKey: .mediaAssetIDs)
        try container.encode(clientOperationID, forKey: .clientOperationID)
        try container.encode(clientID, forKey: .clientID)
        try container.encode(clientSequence, forKey: .clientSequence)
        try container.encode(localCreatedAt, forKey: .localCreatedAt)
        if viewOnce { try container.encode(true, forKey: .viewOnce) }
    }
}

nonisolated struct SendThreadMessageRequest: Encodable {
    let threadID: UUID
    let body: String
    let attachmentMessageID: UUID?
    let mediaAssetIDs: [UUID]
    /// What the message replies to. Each is left out of the request when nil.
    let replyToMessageID: UUID?
    let replyToAnswerID: UUID?
    let replyToGameResultSource: GameConversationSource?
    let clientOperationID: UUID
    let clientID: UUID
    let clientSequence: Int64
    let localCreatedAt: Date
    /// True for a view-once photo or video. Left out of a normal message.
    let viewOnce: Bool?

    init(
        threadID: UUID,
        body: String,
        attachmentMessageID: UUID? = nil,
        mediaAssetIDs: [UUID],
        replyTo: ThreadChatItemID?,
        operation: SyncClientOperation,
        viewOnce: Bool = false
    ) {
        self.threadID = threadID
        self.body = body
        self.attachmentMessageID = attachmentMessageID
        self.mediaAssetIDs = mediaAssetIDs
        replyToMessageID = replyTo?.messageID
        replyToAnswerID = replyTo?.answerID
        replyToGameResultSource = replyTo?.gameResultSource
        clientOperationID = operation.id
        clientID = operation.clientID
        clientSequence = operation.clientSequence
        localCreatedAt = operation.localCreatedAt
        self.viewOnce = viewOnce ? true : nil
    }

    init(
        threadID: UUID,
        payload: SendChatMessagePayload,
        mediaAssetIDs: [UUID],
        operation: SyncClientOperation
    ) {
        self.init(
            threadID: threadID,
            body: payload.body,
            attachmentMessageID: payload.voice?.messageID ?? payload.attachments?.messageID,
            mediaAssetIDs: mediaAssetIDs,
            replyTo: payload.replyTo,
            operation: operation,
            viewOnce: payload.viewOnce
        )
    }

    enum CodingKeys: String, CodingKey {
        case threadID = "p_thread_id"
        case body = "p_body"
        case attachmentMessageID = "p_attachment_message_id"
        case mediaAssetIDs = "p_media_asset_ids"
        case replyToMessageID = "p_reply_to_message_id"
        case replyToAnswerID = "p_reply_to_answer_id"
        case replyToGameResultSource = "p_reply_to_game_result_source"
        case clientOperationID = "p_client_operation_id"
        case clientID = "p_client_id"
        case clientSequence = "p_client_sequence"
        case localCreatedAt = "p_local_created_at"
        case viewOnce = "p_view_once"
    }
}
