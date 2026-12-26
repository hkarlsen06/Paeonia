import Foundation

nonisolated struct ConversationThreadRow: Decodable {
    let threadID: UUID
    let coupleID: UUID
    let kind: String
    let dailyQuestionID: UUID?
    let memoryID: UUID?
    let storyID: UUID?
    var gameKind: GameKind?
    let createdAt: Date
    let updatedAt: Date
    let deletedAt: Date?
    let moderationStatus: String
    let lastMessageID: UUID?
    let lastMessageAt: Date?
    let lastMessageSenderUserID: UUID?
    let lastMessageDeletedAt: Date?
    let lastMessageModerationStatus: String?
    let lastMessageBody: String?
    var lastMessageUnreadable: Bool?
    let lastMessageMediaType: String?
    /// How far this user has read the chat, from any of their devices.
    let viewerReadThroughAt: Date?
    let viewerReadThroughMessageID: UUID?
    /// Whether the partner has read this user's own newest message. Nil when it is not theirs.
    var lastMessageOpened: Bool?
    let topicKey: String?
    let privateTopic: Bool?
    let lastMessageCall: ThreadChatCall?
    let lastMessageTalk: ThreadChatTalk?
    let lastMessageLocationAsk: ThreadChatLocationAsk?
    let hasUnread: Bool
    /// False for a question's chat while no day of the question has both answers shown.
    let available: Bool

    private var subject: ThreadChatSubject? {
        ThreadChatSubject(
            kind: kind, coupleID: coupleID, dailyQuestionID: dailyQuestionID, memoryID: memoryID, storyID: storyID,
            gameKind: gameKind)
    }

    /// The summary of a chat that is shown. Nil for a deleted or hidden thread, such as the
    /// replies to a story that was deleted, and for a chat that can't be opened.
    var summary: ThreadChatSummary? {
        guard deletedAt == nil, moderationStatus == "visible", available, let subject else { return nil }
        let previewIsVisible = lastMessageDeletedAt == nil
            && lastMessageModerationStatus == "visible"
        return ThreadChatSummary(
            threadID: threadID,
            coupleID: coupleID,
            subject: subject,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastMessageID: previewIsVisible ? lastMessageID : nil,
            lastMessageAt: previewIsVisible ? lastMessageAt : nil,
            lastMessageSenderUserID: previewIsVisible ? lastMessageSenderUserID : nil,
            lastMessageBody: previewIsVisible ? lastMessageBody : nil,
            lastMessageMediaType: previewIsVisible ? lastMessageMediaType : nil,
            viewerReadThroughAt: viewerReadThroughAt,
            viewerReadThroughMessageID: viewerReadThroughMessageID,
            topicKey: topicKey,
            isPrivateTopic: privateTopic,
            lastMessageCall: previewIsVisible ? lastMessageCall : nil,
            lastMessageTalk: previewIsVisible ? lastMessageTalk : nil,
            lastMessageLocationAsk: previewIsVisible ? lastMessageLocationAsk : nil,
            hasUnread: hasUnread,
            lastMessageUnreadable: previewIsVisible ? lastMessageUnreadable : nil,
            lastMessageOpened: previewIsVisible ? lastMessageOpened : nil
        )
    }

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case coupleID = "couple_id"
        case kind
        case dailyQuestionID = "daily_question_id"
        case memoryID = "memory_id"
        case storyID = "story_id"
        case gameKind = "game_kind"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
        case moderationStatus = "moderation_status"
        case lastMessageID = "last_message_id"
        case lastMessageAt = "last_message_at"
        case lastMessageSenderUserID = "last_message_sender_user_id"
        case lastMessageDeletedAt = "last_message_deleted_at"
        case lastMessageModerationStatus = "last_message_moderation_status"
        case lastMessageBody = "last_message_body"
        case lastMessageUnreadable = "last_message_unreadable"
        case lastMessageMediaType = "last_message_media_type"
        case viewerReadThroughAt = "viewer_read_through_at"
        case viewerReadThroughMessageID = "viewer_read_through_message_id"
        case lastMessageOpened = "last_message_opened"
        case topicKey = "topic_key"
        case privateTopic = "private_topic"
        case lastMessageCall = "last_message_call"
        case lastMessageTalk = "last_message_talk"
        case lastMessageLocationAsk = "last_message_location_ask"
        case hasUnread = "has_unread"
        case available
    }
}

/// Where `threads:get_conversation_threads` goes on from: the last chat the phone got.
nonisolated struct ThreadSummaryCursor: Codable, Equatable, Sendable {
    let coupleID: UUID
    let updatedAt: Date
    let threadID: UUID

    /// Where the chat sits in the feed's order.
    var position: LiveFeedPosition {
        LiveFeedPosition(updatedAt: updatedAt, id: threadID)
    }

    /// A cursor `LiveFeedOverlap.window` earlier, so a read from it gets the chats that changed
    /// just before this one again.
    var rereadingWindow: ThreadSummaryCursor {
        ThreadSummaryCursor(
            coupleID: coupleID,
            updatedAt: updatedAt.addingTimeInterval(-LiveFeedOverlap.window),
            threadID: LiveFeedOverlap.lowestID
        )
    }

    /// The query's arguments. Without a cursor, the first page.
    static func arguments(after cursor: ThreadSummaryCursor?) -> ThreadSummaryPageRequest {
        ThreadSummaryPageRequest(updatedAfter: cursor?.updatedAt, cursorThreadID: cursor?.threadID)
    }
}

nonisolated struct ThreadSummaryPageRequest: Encodable, Sendable {
    let updatedAfter: Date?
    let cursorThreadID: UUID?

    enum CodingKeys: String, CodingKey {
        case updatedAfter = "p_updated_after"
        case cursorThreadID = "p_cursor_thread_id"
    }
}

/// One page of `threads:get_conversation_threads`: the chats that changed after the cursor,
/// oldest change first. A chat with no summary is no longer shown and leaves the list.
nonisolated struct ThreadSummaryPage: Equatable, Sendable {
    struct Change: Equatable, Sendable {
        let threadID: UUID
        let summary: ThreadChatSummary?
    }

    let changes: [Change]
    /// The last chat of the page. Nil for an empty page, after which the phone is up to date.
    let cursor: ThreadSummaryCursor?

    init(changes: [Change], cursor: ThreadSummaryCursor?) {
        self.changes = changes
        self.cursor = cursor
    }

    init(rows: [ConversationThreadRow]) {
        changes = rows.map { Change(threadID: $0.threadID, summary: $0.summary) }
        cursor = rows.last.map {
            ThreadSummaryCursor(coupleID: $0.coupleID, updatedAt: $0.updatedAt, threadID: $0.threadID)
        }
    }

    /// `summaries` with each change in place: newest message first, chats without one before the others.
    func applied(to summaries: [ThreadChatSummary]) -> [ThreadChatSummary] {
        var result = summaries
        for change in changes {
            result.removeAll { $0.threadID == change.threadID }
            if let summary = change.summary {
                result.append(summary)
            }
        }
        return result.sorted { lhs, rhs in
            if lhs.lastMessageAt != rhs.lastMessageAt {
                guard let left = lhs.lastMessageAt else { return true }
                guard let right = rhs.lastMessageAt else { return false }
                return left > right
            }
            if lhs.createdAt != rhs.createdAt {
                return lhs.createdAt > rhs.createdAt
            }
            return lhs.threadID.uuidString.lowercased() < rhs.threadID.uuidString.lowercased()
        }
    }
}

nonisolated extension ThreadChatSubject {
    /// A chat as a server row names it: its kind, and the id that matches the kind or a game chat's
    /// game. Nil for a kind this build does not know, or a row without that id.
    init?(
        kind: String, coupleID: UUID, dailyQuestionID: UUID?, memoryID: UUID?, storyID: UUID?, gameKind: GameKind?
    ) {
        let subject: ThreadChatSubject? = switch kind {
        case "daily_question": dailyQuestionID.map(ThreadChatSubject.question)
        case "memory": memoryID.map(ThreadChatSubject.memory)
        case "story": storyID.map(ThreadChatSubject.story)
        case "game": gameKind.map { .game(GameChatSubject(coupleID: coupleID, kind: $0)) }
        case "couple": .couple
        default: nil
        }
        guard let subject else { return nil }
        self = subject
    }
}

nonisolated struct ThreadMessageRow: Decodable {
    let threadID: UUID
    let messageID: UUID
    let senderUserID: UUID
    let body: String?
    let createdAt: Date
    let editedAt: Date?
    let bodyRevision: UUID?
    var verifiedOperationID: UUID?
    var verifiedRoute: String?
    var unreadable: Bool?
    let deletedAt: Date?
    let moderationStatus: String
    let media: [MediaRow]?
    let replyToMessageID: UUID?
    let replyToAnswerID: UUID?
    var replyToGameResultSource: GameConversationSource?
    let reactions: [EmojiReaction]
    /// Set on a call's row in "Just us".
    var call: ThreadChatCall?
    /// Set on an ask to talk in "Just us".
    var talk: ThreadChatTalk?
    /// Set on an ask for location in "Just us".
    var locationAsk: ThreadChatLocationAsk?
    /// `"unopened"`, `"opened"` or `"expired"` on a photo or video sent to view once. An
    /// opened or expired one comes with no media.
    var viewOnce: ThreadChatViewOnce?
    var savedByUserID: UUID?
    var screenshotAt: Date?
    /// Names this state of the row. Sent only to a reader that keeps its own copy.
    var digest: String?

    nonisolated struct MediaRow: Decodable {
        let mediaAssetID: UUID
        let mediaType: String
        var mimeType: String?
        let width: Int?
        let height: Int?
        let durationMs: Int?
        var accessibilityText: String?

        var voice: ThreadChatVoice {
            ThreadChatVoice(mediaAssetID: mediaAssetID, durationMs: durationMs, transcript: accessibilityText)
        }

        /// Nil for a voice recording, or a kind this version of the app can't show.
        var attachment: ThreadChatAttachment? {
            let kind: ThreadChatAttachment.Kind? = switch mediaType {
            case "image": mimeType == "image/gif" ? .gif : .photo
            case "video": .video
            default: nil
            }
            return kind.map {
                ThreadChatAttachment(
                    kind: $0, mediaAssetID: mediaAssetID, width: width, height: height,
                    durationMs: durationMs, accessibilityText: accessibilityText
                )
            }
        }

        enum CodingKeys: String, CodingKey {
            case mediaAssetID = "media_asset_id"
            case mediaType = "media_type"
            case mimeType = "mime_type"
            case width
            case height
            case durationMs = "duration_ms"
            case accessibilityText = "accessibility_text"
        }
    }

    func message(subjectID: UUID) -> ThreadChatMessage? {
        guard moderationStatus == "visible" else { return nil }
        // A message its sender took back stays as a bare marker. The server sends no text,
        // files or reactions with it.
        if let deletedAt { return takenBack(subjectID: subjectID, at: deletedAt) }
        if unreadable == true { return unavailable(subjectID: subjectID) }
        let media = media ?? []
        let voice = media.first { $0.mediaType == "voice" }?.voice
        let attachments = media.compactMap { media -> ThreadChatAttachment? in
            guard var attachment = media.attachment else { return nil }
            attachment.mediaContext = .init(.chat, parentID: messageID, authorID: senderUserID)
            return attachment
        }
        guard body != nil || voice != nil || !attachments.isEmpty || call != nil || talk != nil
            || locationAsk != nil || viewOnce != nil
        else { return nil }
        return ThreadChatMessage(
            id: messageID,
            threadID: threadID,
            subjectID: subjectID,
            senderUserID: senderUserID,
            body: body ?? "",
            createdAt: createdAt,
            clientOperationID: verifiedOperationID,
            delivery: .sent,
            voice: voice,
            attachments: attachments.isEmpty ? nil : attachments,
            replyTo: replyToGameResultSource.map(ThreadChatItemID.gameResult)
                ?? ThreadChatItemID(messageID: replyToMessageID, answerID: replyToAnswerID),
            editedAt: editedAt,
            bodyRevision: bodyRevision,
            reactions: reactions,
            call: call,
            talk: talk,
            locationAsk: locationAsk,
            viewOnce: viewOnce,
            savedByUserID: savedByUserID,
            screenshotAt: screenshotAt
        )
    }

    private func unavailable(subjectID: UUID) -> ThreadChatMessage {
        ThreadChatMessage(
            id: messageID, threadID: threadID, subjectID: subjectID, senderUserID: senderUserID,
            body: "", createdAt: createdAt, clientOperationID: nil, delivery: .sent,
            editedAt: editedAt, bodyRevision: bodyRevision, unreadable: true
        )
    }

    private func takenBack(subjectID: UUID, at deletedAt: Date) -> ThreadChatMessage {
        ThreadChatMessage(
            id: messageID,
            threadID: threadID,
            subjectID: subjectID,
            senderUserID: senderUserID,
            body: "",
            createdAt: createdAt,
            clientOperationID: nil,
            delivery: .sent,
            deletedAt: deletedAt
        )
    }

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case messageID = "message_id"
        case senderUserID = "sender_user_id"
        case body
        case createdAt = "created_at"
        case editedAt = "edited_at"
        case bodyRevision = "body_revision"
        case verifiedOperationID = "verified_operation_id"
        case verifiedRoute = "verified_route"
        case unreadable
        case deletedAt = "deleted_at"
        case moderationStatus = "moderation_status"
        case media
        case replyToMessageID = "reply_to_message_id"
        case replyToAnswerID = "reply_to_answer_id"
        case replyToGameResultSource = "reply_to_game_result_source"
        case reactions
        case call
        case talk
        case locationAsk = "location_ask"
        case viewOnce = "view_once"
        case savedByUserID = "saved_by_user_id"
        case screenshotAt = "screenshot_at"
        case digest
    }
}

nonisolated struct ThreadMessagesPageRow: Decodable {
    let messages: [ThreadMessageRow]
    let hasMore: Bool
    /// Every message of the page as `<message id>:<digest>`, when the request asked for names.
    var window: [String]?

    func checkedPage(threadID: UUID, subjectID: UUID) throws -> ThreadChatMessagePage {
        guard messages.allSatisfy({ $0.belongs(to: threadID, subjectID: subjectID) }) else {
            throw ContentProtectionError.wrongContext
        }
        return page(subjectID: subjectID)
    }

    func page(subjectID: UUID) -> ThreadChatMessagePage {
        ThreadChatMessagePage(
            messages: messages.compactMap { $0.message(subjectID: subjectID) },
            hasMore: hasMore,
            oldestAt: messages.first?.createdAt
        )
    }

    enum CodingKeys: String, CodingKey {
        case messages
        case hasMore = "has_more"
        case window
    }
}

nonisolated struct PresenceRow: Decodable {
    let partnerInChat: Bool
    let partnerTyping: Bool
    let partnerLastReadMessageID: UUID?

    var presence: ThreadChatPresence {
        ThreadChatPresence(
            partnerIsInChat: partnerInChat, partnerIsTyping: partnerTyping,
            partnerLastReadMessageID: partnerLastReadMessageID)
    }

    enum CodingKeys: String, CodingKey {
        case partnerInChat = "partner_in_chat"
        case partnerTyping = "partner_typing"
        case partnerLastReadMessageID = "partner_last_read_message_id"
    }
}
