import Foundation

nonisolated struct ThreadChatSummary: Codable, Equatable, Sendable {
    let threadID: UUID
    let coupleID: UUID
    /// What the chat is about: a question, a memory or a story. A couple has one chat for each.
    let subject: ThreadChatSubject
    let createdAt: Date
    let updatedAt: Date
    let lastMessageID: UUID?
    let lastMessageAt: Date?
    let lastMessageSenderUserID: UUID?
    var lastMessageBody: String?
    /// The media type of the newest message's first attachment ("image", "video" or "voice").
    var lastMessageMediaType: String?
    /// The timestamp and message ID read on any device, compared as one cursor.
    var viewerReadThroughAt: Date?
    var viewerReadThroughMessageID: UUID?
    /// The topic of a topic question's chat, nil for a daily question.
    var topicKey: String?
    /// The chat belongs to a private topic (Flirt), so nothing about it shows outside it.
    var isPrivateTopic: Bool?
    /// Set when the newest message is a call's row in "Just us".
    var lastMessageCall: ThreadChatCall?
    /// Set when the newest message is an ask to talk in "Just us".
    var lastMessageTalk: ThreadChatTalk?
    /// Set when the newest message is an ask for location in "Just us".
    var lastMessageLocationAsk: ThreadChatLocationAsk?
    /// The server counts a message from the partner after the user's read mark on any device. A
    /// finished call and a call the user declined do not count, so an unread message can sit
    /// under a newer call.
    var hasUnread = false
    var lastMessageUnreadable: Bool?
    /// The partner has read the user's own newest message. Nil when the newest message is the
    /// partner's, and while the server has not said, as for a message that is still sending.
    var lastMessageOpened: Bool?

    /// The question the chat is about, nil for a memory's or a story's chat.
    var questionID: UUID? {
        subject.kind == .question ? subject.id : nil
    }

    /// What to show for the newest message. A shown message with no text has an
    /// attachment, because the server only leaves out the text of hidden messages.
    var lastMessagePreview: String? {
        if lastMessageUnreadable == true { return String(localized: .chatsMessageUnavailableHere) }
        if let lastMessageCall { return lastMessageCall.preview }
        if let lastMessageTalk { return lastMessageTalk.preview }
        if let lastMessageLocationAsk { return lastMessageLocationAsk.preview }
        if let body = lastMessageBody?.trimmedNonEmpty { return body }
        guard lastMessageID != nil else { return nil }
        let label: LocalizedStringResource = switch lastMessageMediaType {
        case "voice": .dailyChatVoicePreview
        case "video": .mediaVideoLabel
        default: .dailyChatPhotoPreview
        }
        return String(localized: label)
    }

    /// The partner wrote something the user has not read: `readThrough` on this phone, or
    /// `viewerReadThroughAt` on any of their devices. A newest message from the partner that
    /// arrived after the server's count decides it here. Anything older is the server's
    /// `hasUnread`. A finished call and one the user declined never make the chat unread. A
    /// missed one does.
    func isUnread(by userID: UUID, readThrough: ThreadChatMessageCursor?) -> Bool {
        guard let lastMessageAt, let lastMessageID else { return false }
        let newest = ThreadChatMessageCursor(createdAt: lastMessageAt, messageID: lastMessageID)
        if let newestRead = latestReadCursor(onThisPhone: readThrough), newestRead >= newest {
            return false
        }
        let newestCounts = lastMessageSenderUserID.map { $0 != userID } == true
            && lastMessageCall?.marksUnread != false
            && lastMessageTalk?.marksUnread != false
            && lastMessageLocationAsk?.marksUnread != false
        return newestCounts || hasUnread
    }

    /// Where the newest message stands, or who called. Nil for an ask to talk and an ask for location,
    /// which nobody opens, for the user's own message the server has not said anything about, and while
    /// an older message from the partner is unread under the user's own or under a call.
    func status(for userID: UUID, isUnread: Bool) -> ThreadChatStatus? {
        guard lastMessageID != nil, let sender = lastMessageSenderUserID,
              lastMessageTalk == nil, lastMessageLocationAsk == nil else { return nil }
        if let lastMessageCall {
            if isUnread { return sender != userID && lastMessageCall.marksUnread ? .missedCall : nil }
            return sender == userID ? .outgoingCall : .incomingCall
        }
        if sender != userID { return isUnread ? .received : .read }
        guard !isUnread, let lastMessageOpened else { return nil }
        return lastMessageOpened ? .opened : .sent
    }

    /// The furthest read position saved on this phone or received from another device.
    func latestReadCursor(onThisPhone readThrough: ThreadChatMessageCursor?) -> ThreadChatMessageCursor? {
        let serverRead = viewerReadThroughAt.flatMap { date in
            viewerReadThroughMessageID.map { ThreadChatMessageCursor(createdAt: date, messageID: $0) }
        }
        return [readThrough, serverRead].compactMap(\.self).max()
    }
}

/// Where a chat's newest message stands, or a question's newest answer, for the icon on its card.
nonisolated enum ThreadChatStatus: Equatable, Sendable {
    /// The user's own, which the partner has not opened.
    case sent
    /// The user's own, which the partner has opened.
    case opened
    /// The partner's, which the user has not read.
    case received
    /// The partner's, which the user has read.
    case read
    /// The user called, answered or not.
    case outgoingCall
    /// The partner called, and nothing is left to see.
    case incomingCall
    /// The partner called and the user has not seen it.
    case missedCall
}

/// One read of a thread's messages, oldest first. The newest page follows the chat live,
/// and older pages load when the person scrolls up.
nonisolated struct ThreadChatMessagePage: Equatable, Sendable {
    /// The messages the chat shows. The server also sends removed ones, which are left out.
    var messages: [ThreadChatMessage]
    /// Older messages exist on the server.
    var hasMore: Bool
    /// When the oldest message in the read was written, removed ones included.
    var oldestAt: Date?
}

/// The oldest message the phone has. The next page of older messages comes before it.
nonisolated struct ThreadChatMessageCursor: Codable, Comparable, Sendable {
    let createdAt: Date
    let messageID: UUID

    static func < (lhs: Self, rhs: Self) -> Bool {
        (lhs.createdAt, lhs.messageID.uuidString.lowercased())
            < (rhs.createdAt, rhs.messageID.uuidString.lowercased())
    }
}

/// Where a message stands between this phone and the server.
nonisolated enum ThreadChatDelivery: String, Codable, Sendable {
    /// On the server. Every message from the partner is sent.
    case sent
    /// Waiting in the send queue.
    case sending
    /// The send queue gave up. It stays on this phone until the person sends it
    /// again or deletes it.
    case failed
}

nonisolated struct ThreadChatMessage: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let threadID: UUID?
    /// The question whose chat the message belongs to.
    let subjectID: UUID
    let senderUserID: UUID
    let body: String
    let createdAt: Date
    let clientOperationID: UUID?
    var delivery: ThreadChatDelivery
    /// Set when the message is a voice message instead of text.
    var voice: ThreadChatVoice?
    /// Photos, GIFs and videos in the message, in order. The text, if any, is their caption.
    var attachments: [ThreadChatAttachment]?
    /// The earlier message or the answer this one replies to.
    var replyTo: ThreadChatItemID?
    /// When the sender last changed the text.
    var editedAt: Date?
    /// An edit names the exact message version being changed. While the live row is in flight
    /// the send receipt already knows the original revision, which is the operation id.
    var bodyRevision: UUID?
    var revisionForEditing: UUID { bodyRevision ?? clientOperationID ?? id }
    /// Who reacted with what, as the server last sent it.
    var reactions: [EmojiReaction] = []
    /// When the sender took the message back. The message then keeps only who sent it and
    /// when, so the chat can say it was deleted. A pending delete on this phone sets it
    /// too, before the server has heard.
    var deletedAt: Date?
    /// A permanent refusal applies only to this local copy until the server refreshes it.
    var deleteRefused: Bool?
    /// Set when the message is a call's row in "Just us". The sender is the caller, and there
    /// is no text. Nobody can react to, edit or delete it. A decline's reply and a voice or video
    /// message from the no-answer screen reply to it, but the chat offers no reply on it.
    var call: ThreadChatCall?
    /// Set when the message is an ask to talk in "Just us". The sender asked, and like a call's
    /// row it has no text and takes no reply, reaction, edit or delete.
    var talk: ThreadChatTalk?
    /// Set when the message is an ask for location in "Just us", a row like an ask to talk's.
    var locationAsk: ThreadChatLocationAsk?
    /// Set while the message is a photo or video sent to view once. Nil on a normal message,
    /// also one that somebody kept.
    var viewOnce: ThreadChatViewOnce?
    /// Who kept a view-once message in the chat.
    var savedByUserID: UUID?
    /// When the partner first took a screenshot or recorded the screen while a view-once
    /// message was open.
    var screenshotAt: Date?
    /// The signed message is present, but this phone lacks a key for it.
    var unreadable: Bool?
    /// The couple this person wrote the message in, on a copy made here before the server had it. Nil on
    /// the server's own copies, and on copies from before 1.1.1 until `claimUnsentMessages`.
    var coupleID: UUID?

    /// A row the server writes for a call or an ask, not one anybody typed.
    var isServerRow: Bool { call != nil || talk != nil || locationAsk != nil }

    var isDeleted: Bool { deletedAt != nil }

    /// How many messages one read of a thread asks for.
    static let pageSize = 50

    /// How long after sending the sender can change a message. The server checks it too.
    static let editWindow: TimeInterval = 5 * 60

    /// The user's own sent message with text, still inside the edit window. A voice
    /// message has no text to change. A question's answers are not chat messages, so
    /// they never get here.
    func canEdit(by userID: UUID?, now: Date = .now) -> Bool {
        senderUserID == userID && delivery == .sent && !isDeleted
            && threadID != nil && voice == nil
            && viewOnce == nil && !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && now.timeIntervalSince(createdAt) <= Self.editWindow
    }

    /// The user's own message that is on the server and still shown. They can take back
    /// text, attachments and voice messages, with no time limit. A message that is still
    /// sending or failed is removed from this phone instead (`isUnsent`).
    func canDelete(by userID: UUID?) -> Bool {
        senderUserID == userID && !isDeleted && !isServerRow && (isUnsent || threadID != nil)
    }

    /// No delivery confirmation yet. A send may have reached the server despite a lost response.
    var isUnsent: Bool { delivery != .sent }

    /// An older build can have kept two couples' messages under the same subject, since "Just us" is one
    /// subject in every couple. The thread tells them apart. Words that were to start the chat have none,
    /// and show only in the couple they were written in: they can be sent again from there. Unsent words
    /// outlast the list of chats (`hideSharedChats`), so without a couple they wait until it is back.
    func belongs(to couple: UUID, threadID current: UUID?) -> Bool {
        if isUnsent {
            if let coupleID, coupleID != couple { return false }
            if threadID == nil { return coupleID != nil || subjectID != ThreadChatSubject.coupleChatID }
            if coupleID == nil, current == nil { return false }
        }
        guard let current, let threadID else { return true }
        return threadID == current
    }

    /// What is left of a message once its sender took it back: who sent it and when.
    var takenBack: ThreadChatMessage {
        ThreadChatMessage(
            id: id,
            threadID: threadID,
            subjectID: subjectID,
            senderUserID: senderUserID,
            body: "",
            createdAt: createdAt,
            clientOperationID: clientOperationID,
            delivery: .sent,
            deletedAt: deletedAt ?? .now
        )
    }

    /// Shows the messages the user has taken back on this phone as deleted. The server may
    /// still send them as shown until it has heard, and they must not flash back.
    static func applyingDeletions(
        _ messages: [ThreadChatMessage],
        deletions: ThreadChatPendingDeletions
    ) -> [ThreadChatMessage] {
        guard !deletions.isEmpty else { return messages }
        return messages.map { message in
            guard !message.isDeleted, let deletedAt = deletions.deletedAt(of: message) else { return message }
            var gone = message.takenBack
            gone.deletedAt = deletedAt
            return gone
        }
    }

    /// The media files of the messages that `incoming` shows as deleted while `cached`
    /// still has them, which this phone no longer needs.
    static func mediaAssetIDsDeleted(
        in incoming: [ThreadChatMessage],
        comparedTo cached: [ThreadChatMessage]
    ) -> [UUID] {
        let deletedIDs = Set(incoming.filter(\.isDeleted).map(\.id))
        return cached.filter { !$0.isDeleted && deletedIDs.contains($0.id) }.flatMap(\.mediaAssetIDs)
    }

    /// The uploaded files of the message's attachments or voice recording.
    var mediaAssetIDs: [UUID] {
        (attachments ?? []).compactMap(\.mediaAssetID) + [voice?.mediaAssetID].compactMap(\.self)
    }

    static func visibleOrdered(
        remote: [ThreadChatMessage],
        optimistic: [ThreadChatMessage]
    ) -> [ThreadChatMessage] {
        var messagesByID = Dictionary(
            remote.map { ($0.id, $0) },
            uniquingKeysWith: { _, latest in latest }
        )

        for message in optimistic where message.isUnsent {
            if messagesByID.values.contains(where: { $0.replacesPendingCopy(message) }) { continue }
            messagesByID[message.id] = message
        }

        return messagesByID.values.sorted {
            if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
            return $0.id.uuidString < $1.id.uuidString
        }
    }

    /// A one-shot read of a thread can be older than a send's confirmation that landed
    /// while the request was in flight, so a save of the read keeps every confirmed cached
    /// message that the read lacks and that is newer than the read's newest message. Older
    /// ones stay dropped, so a message the server removed disappears.
    static func keepingNewerCached(
        _ snapshot: [ThreadChatMessage],
        cached: [ThreadChatMessage]
    ) -> [ThreadChatMessage] {
        let newest = snapshot.map(\.createdAt).max() ?? .distantPast
        let snapshotIDs = Set(snapshot.map(\.id))
        return snapshot + cached.filter {
            $0.delivery == .sent && !snapshotIDs.contains($0.id) && $0.createdAt > newest
        }
    }

    /// A page of the thread replaces only the newest part of the cached chat. When older
    /// messages exist on the server, the confirmed cached ones from before the page's
    /// oldest message stay, because earlier loads of older pages put them there.
    /// They stay only when the page overlaps the cache. A page with no message in common
    /// means more than a page arrived since the cache was saved, and keeping the older
    /// messages would leave a hole that loading older messages never fills.
    static func keepingOlderCached(
        _ page: ThreadChatMessagePage,
        remote: [ThreadChatMessage],
        cached: [ThreadChatMessage]
    ) -> [ThreadChatMessage] {
        guard page.hasMore, let oldestAt = page.oldestAt else { return remote }
        let confirmed = cached.filter { $0.delivery == .sent }
        let pageIDs = Set(page.messages.map(\.id))
        guard confirmed.contains(where: { pageIDs.contains($0.id) }) else { return remote }
        return remote + confirmed.filter { $0.createdAt < oldestAt }
    }

    /// Links live server copies of this device's still-sending messages to their
    /// operations. The live query can deliver a message before the send's own
    /// response confirms it, and the server copy carries no client operation id,
    /// so `visibleOrdered` would show it twice.
    ///
    /// A server message that already has an operation id in `cached` keeps it, so
    /// the next live result before the send's response does not drop the link. A
    /// server message that the cache has not seen yet is matched to the oldest
    /// sending message with the same sender and text, and takes over that message's
    /// operation id. A message with the same text sent earlier is already in
    /// `cached` and never matches again.
    static func claimingPending(
        remote: [ThreadChatMessage],
        cached: [ThreadChatMessage],
        pending: [ThreadChatMessage]
    ) -> [ThreadChatMessage] {
        let confirmed = cached.filter { $0.delivery == .sent }
        let claimedOperations = Dictionary(
            confirmed.compactMap { message in message.clientOperationID.map { (message.id, $0) } },
            uniquingKeysWith: { first, _ in first }
        )
        let claimedOperationIDs = Set(claimedOperations.values)
        var waiting = pending
            .filter { message in
                guard message.delivery == .sending, let operationID = message.clientOperationID else { return false }
                return !claimedOperationIDs.contains(operationID)
            }
            .sorted { $0.createdAt < $1.createdAt }
        guard !waiting.isEmpty || !claimedOperations.isEmpty else { return remote }

        let knownIDs = Set(confirmed.map(\.id))
        return remote.sorted { $0.createdAt < $1.createdAt }.map { message in
            guard message.clientOperationID == nil else { return message }
            if let operationID = claimedOperations[message.id] {
                return message.confirmed(by: operationID)
            }
            guard !knownIDs.contains(message.id),
                  let index = waiting.firstIndex(where: { $0.isSameSend(as: message) })
            else { return message }
            return message.confirmed(by: waiting.remove(at: index).clientOperationID)
        }
    }

    /// Protected texts and attachments keep their client id. Older text rows lack one.
    private func isSameSend(as remote: ThreadChatMessage) -> Bool {
        guard senderUserID == remote.senderUserID else { return false }
        if remote.bodyRevision != nil || hasMedia || remote.hasMedia { return id == remote.id }
        return body == remote.body
    }

    private func confirmed(by operationID: UUID?) -> ThreadChatMessage {
        ThreadChatMessage(
            id: id, threadID: threadID, subjectID: subjectID,
            senderUserID: senderUserID, body: body, createdAt: createdAt,
            clientOperationID: operationID, delivery: .sent,
            voice: voice, attachments: attachments,
            replyTo: replyTo, editedAt: editedAt, bodyRevision: bodyRevision,
            reactions: reactions,
            deletedAt: deletedAt, deleteRefused: deleteRefused,
            call: call, talk: talk, locationAsk: locationAsk,
            viewOnce: viewOnce,
            savedByUserID: savedByUserID,
            screenshotAt: screenshotAt, unreadable: unreadable
        )
    }

    /// A view-once message counts, also once its photo or video is gone.
    var hasMedia: Bool {
        voice != nil || !(attachments ?? []).isEmpty || viewOnce != nil
    }

    /// The server's name for the message's first file, which the chat's preview reads.
    var summaryMediaType: String? {
        voice != nil ? "voice" : attachments?.first?.kind.serverMediaType
    }
}

/// A message in the chat or one of the answers on the page: what a reply points at, or
/// what a reaction is on. The server keeps them apart, for example as
/// `reply_to_message_id` and `reply_to_answer_id`.
nonisolated enum ThreadChatItemID: Codable, Hashable, Sendable {
    case message(UUID)
    case answer(UUID)
    case gameResult(GameConversationSource)

    var messageID: UUID? {
        if case let .message(id) = self { return id }
        return nil
    }

    var answerID: UUID? {
        if case let .answer(id) = self { return id }
        return nil
    }

    var gameResultSource: GameConversationSource? {
        if case let .gameResult(source) = self { return source }
        return nil
    }

    /// What the shared reactions call this message or answer.
    var reactionTarget: ReactionTarget? {
        switch self {
        case let .message(id): .threadMessage(id)
        case let .answer(id): .dailyAnswer(id)
        case .gameResult: nil
        }
    }

    init?(reactionTarget: ReactionTarget) {
        switch reactionTarget.kind {
        case .threadMessage: self = .message(reactionTarget.id)
        case .dailyAnswer: self = .answer(reactionTarget.id)
        default: return nil
        }
    }

    init?(messageID: UUID?, answerID: UUID?) {
        if let messageID {
            self = .message(messageID)
        } else if let answerID {
            self = .answer(answerID)
        } else {
            return nil
        }
    }
}

/// The message or answer the composer's next message replies to.
nonisolated enum ThreadChatReplyTarget: Equatable, Sendable {
    case message(ThreadChatMessage)
    case answer(DailyQuestionAnswerDetail)
    case gameResult(GameChatResultReference)

    var id: ThreadChatItemID {
        switch self {
        case let .message(message): .message(message.id)
        case let .answer(answer): .answer(answer.answerID)
        case let .gameResult(result): .gameResult(result.source)
        }
    }
}

/// The recording in a voice message.
nonisolated struct ThreadChatVoice: Codable, Equatable, Sendable {
    /// The uploaded recording. Nil until the message is sent.
    var mediaAssetID: UUID?
    /// The recording on this phone while it sends, or after it failed, so it plays
    /// without a download and can be sent again.
    var data: Data?
    var durationMs: Int?
    var transcript: String?
}

/// A queued voice message. The upload operations are fixed here, so a retry never
/// uploads the recording twice.
nonisolated struct ThreadChatVoicePayload: Codable, Equatable, Sendable {
    /// The upload is reserved under this id, and the server gives the message the same id.
    let messageID: UUID
    let data: Data
    let durationMs: Int
    let reserveOperation: SyncClientOperation
    let finalizeOperation: SyncClientOperation
    var transcript: String?

    var pendingVoice: ThreadChatVoice {
        ThreadChatVoice(data: data, durationMs: durationMs, transcript: transcript)
    }
}

/// A queued first message, which starts the chat of a question, a memory or a story.
nonisolated struct CreateChatThreadPayload: Codable, Equatable, Sendable {
    let subject: ThreadChatSubject
    let coupleID: UUID
    let body: String
    var voice: ThreadChatVoicePayload?
    var attachments: ThreadChatAttachmentsPayload?
    /// The first message can reply to an answer. There are no messages to reply to yet.
    var replyToAnswerID: UUID?
    var replyToGameResultSource: GameConversationSource?
    /// A view-once photo or video can start a chat (`SendChatMessagePayload.viewOnce`).
    var viewOnce = false
}

nonisolated struct SendChatMessagePayload: Codable, Equatable, Sendable {
    let subject: ThreadChatSubject
    let coupleID: UUID
    let threadID: UUID?
    let body: String
    var voice: ThreadChatVoicePayload?
    var attachments: ThreadChatAttachmentsPayload?
    var replyTo: ThreadChatItemID?
    /// One photo or video the partner can open once, with no text and no reply.
    var viewOnce = false
}

/// A queued delete of a message the user took back.
nonisolated struct DeleteChatMessagePayload: Codable, Equatable, Sendable {
    enum Target: Codable, Equatable, Sendable {
        /// A message the phone knows the server has.
        case message(UUID)
        /// A message whose send was tried and may have reached the server. The delete waits until that send can't
        /// arrive any more.
        case sentBy(operationID: UUID)
    }

    let subjectID: UUID
    let target: Target
    /// The ID that the send gives its message. Nil for `.message`, and in what builds up to 1.1 queued.
    var sentMessageID: UUID?

    /// The message to delete. Every send names its message itself, and a text takes its operation's ID.
    var messageID: UUID {
        switch target {
        case let .message(id): id
        case let .sentBy(operationID): sentMessageID ?? operationID
        }
    }
}

/// The messages the user took back whose delete the server has not confirmed, with the
/// time they were taken back.
nonisolated struct ThreadChatPendingDeletions: Equatable, Sendable {
    var byMessageID: [UUID: Date] = [:]
    /// Keyed by the client operation that sent the message. `byMessageID` has these messages too, because the
    /// server's copy names no operation.
    var bySendOperationID: [UUID: Date] = [:]
    /// The message of each of those sends.
    var messageIDs: [UUID: UUID] = [:]

    var isEmpty: Bool { byMessageID.isEmpty && bySendOperationID.isEmpty }

    func deletedAt(of message: ThreadChatMessage) -> Date? {
        byMessageID[message.id] ?? message.clientOperationID.flatMap { bySendOperationID[$0] }
    }
}

nonisolated struct ThreadChatMessageResponse: Decodable, Equatable, Sendable {
    let threadID: UUID
    let messageID: UUID

    enum CodingKeys: String, CodingKey {
        case threadID = "thread_id"
        case messageID = "message_id"
    }
}
