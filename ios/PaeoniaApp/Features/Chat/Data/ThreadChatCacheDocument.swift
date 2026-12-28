import Foundation

nonisolated struct ThreadChatCacheEnvelope<Document: Codable>: Codable {
    let schemaVersion: Int
    let document: Document
}

/// What the cache keeps for a user outside any one chat. It is small, so the
/// cache rewrites it whole.
nonisolated struct ThreadChatCoreDocument: Codable, Equatable {
    /// Newest ids last.
    static let seenAnswerLimit = 1_000

    var summaries: [ThreadChatSummary] = []
    /// What a chat's preview was before the user's own waiting message took it, for when they take that back. The
    /// phone may not have loaded that message into the chat. Nil in files from before it was kept.
    var summariesBehindUnsent: [ThreadChatSummary]?
    /// The last chat `threads:get_conversation_threads` sent. Nil before its first page.
    var summaryCursor: ThreadSummaryCursor?
    var readThroughByThreadID: [String: ThreadChatMessageCursor] = [:]
    var seenPartnerAnswerInstanceIDs: [String] = []
    /// The daily question whose exchange the person hid on Us. Only the newest matters, since a
    /// new question shows as usual. Nil in files from before it was kept.
    var hiddenExchangeInstanceID: String?
    /// The daily question under which Us told the person that they can hide the words. It says so on
    /// one day only.
    var hidingTipInstanceID: String?

    /// The cursor's key changed when chats got `lastMessageOpened`. A file from before then has no
    /// cursor under this key, so the phone gets every chat once more, now with the field.
    private enum CodingKeys: String, CodingKey {
        case summaries, summariesBehindUnsent
        case summaryCursor = "openedSummaryCursor"
        case readThroughByThreadID, seenPartnerAnswerInstanceIDs, hiddenExchangeInstanceID, hidingTipInstanceID
    }

    /// Applies one page of changed chats. A page of another couple than the kept cursor's starts over.
    /// The cursor only moves forward, since the live feed reads a little before it again.
    mutating func apply(_ page: ThreadSummaryPage) {
        if let kept = summaryCursor, let next = page.cursor, kept.coupleID != next.coupleID {
            summaries = []
            summariesBehindUnsent = nil
            summaryCursor = nil
        }
        summariesBehindUnsent?.removeAll { kept in page.changes.contains { $0.threadID == kept.threadID } }
        summaries = page.applied(to: summaries)
        if let next = page.cursor, summaryCursor.map({ $0.position < next.position }) ?? true {
            summaryCursor = next
        }
    }

    /// Forgets the oldest ids past the limit. An answer that old no longer shows as new.
    mutating func trimSeenPartnerAnswers() {
        let extra = seenPartnerAnswerInstanceIDs.count - Self.seenAnswerLimit
        if extra > 0 { seenPartnerAnswerInstanceIDs.removeFirst(extra) }
    }
}

/// What the cache keeps for one chat subject: its messages and, for a question, its rounds.
/// Each subject has its own file, so a new message rewrites only that chat.
nonisolated struct ThreadChatSubjectDocument: Codable, Equatable {
    var messages: [ThreadChatMessage] = []
    var rounds: DailyQuestionChatRoundsRow?
    var gameResult: GameConversationResult?
    var gameTimeline: GameChatTimeline?
}

/// A message the server accepted, in the terms the cache needs to replace the copy
/// shown while it was sending.
nonisolated struct ThreadChatConfirmedSend {
    let subject: ThreadChatSubject
    let coupleID: UUID
    let clientOperationID: UUID
    let threadID: UUID
    let messageID: UUID
    let body: String
    let senderUserID: UUID
    let createdAt: Date
    /// The uploaded attachments in order, then the voice recording.
    var mediaAssetIDs: [UUID] = []
    /// What the chat's preview calls a message with no text, as the server names it.
    var mediaType: String?
    /// The person deleted the message before this answer came, and its delete still waits.
    var isTakenBack = false

    fileprivate var mediaContext: MediaReadContext { .init(.chat, parentID: messageID, authorID: senderUserID) }
}

nonisolated extension ThreadChatSubjectDocument {
    /// Only what `owner` wrote here and never got sent, or nil when there is nothing. Words that an earlier version
    /// kept without their couple get it from the list of chats, which is about to go.
    func unsent(by owner: UUID, in chats: [ThreadChatSummary]) -> Self? {
        let own = messages.filter { $0.isUnsent && !$0.isDeleted && $0.senderUserID == owner }.map { message in
            var message = message
            if message.coupleID == nil, let thread = message.threadID {
                message.coupleID = chats.first { $0.threadID == thread }?.coupleID
            }
            return message
        }
        return own.isEmpty ? nil : Self(messages: own)
    }

    mutating func storeConfirmedMessage(_ send: ThreadChatConfirmedSend) -> Bool {
        // A live read may have supplied the message, an edit or a deletion
        // while the acknowledgment was in flight. Keep that newer state.
        if messages.contains(where: {
            ($0.id == send.messageID || $0.clientOperationID == send.clientOperationID) &&
                (!$0.isUnsent || $0.isDeleted)
        }) {
            messages.removeAll {
                $0.clientOperationID == send.clientOperationID && $0.isUnsent && !$0.isDeleted
            }
            return false
        }
        let index = messages.firstIndex(where: { $0.clientOperationID == send.clientOperationID })
        // A voice message keeps playing from this phone's copy until the server's
        // copy, which carries the uploaded file, replaces it. Attachments learn their
        // uploaded ids and the same read context as a live row, so a GIF or video can
        // play from the cache once the outgoing file is gone.
        // A view-once message keeps none of its bytes on the sender's phone once it is sent.
        let viewOnce = index.flatMap { messages[$0].viewOnce }
        let attachments = index.flatMap { messages[$0].attachments }.map { attachments in
            attachments.enumerated().map { offset, attachment in
                var uploaded = attachment
                if send.mediaAssetIDs.indices.contains(offset) { uploaded.mediaAssetID = send.mediaAssetIDs[offset] }
                if viewOnce == nil, uploaded.mediaAssetID != nil { uploaded.mediaContext = send.mediaContext }
                if viewOnce != nil { uploaded.local = nil }
                return uploaded
            }
        }
        let confirmed = ThreadChatMessage(
            id: send.messageID,
            threadID: send.threadID,
            subjectID: send.subject.id,
            senderUserID: send.senderUserID,
            body: send.body,
            createdAt: send.createdAt,
            clientOperationID: send.clientOperationID,
            delivery: .sent,
            voice: index.flatMap { messages[$0].voice },
            attachments: attachments,
            replyTo: index.flatMap { messages[$0].replyTo },
            viewOnce: viewOnce
        )
        if let index {
            messages[index] = send.isTakenBack ? confirmed.takenBack : confirmed
        } else {
            messages.append(send.isTakenBack ? confirmed.takenBack : confirmed)
        }
        return true
    }
}

nonisolated extension ThreadChatCoreDocument {
    /// The chat's preview shows the newest message the phone knows about.
    mutating func updateSummary(for message: ThreadChatMessage) {
        guard let threadID = message.threadID,
              let index = summaries.firstIndex(where: { $0.threadID == threadID }) else { return }
        let summary = summaries[index]
        summaries[index] = ThreadChatSummary(
            threadID: summary.threadID,
            coupleID: summary.coupleID,
            subject: summary.subject,
            createdAt: summary.createdAt,
            updatedAt: message.createdAt,
            lastMessageID: message.id,
            lastMessageAt: message.createdAt,
            lastMessageSenderUserID: message.senderUserID,
            lastMessageBody: message.unreadable == true ? nil : message.body,
            lastMessageMediaType: message.summaryMediaType,
            viewerReadThroughAt: summary.viewerReadThroughAt,
            viewerReadThroughMessageID: summary.viewerReadThroughMessageID,
            topicKey: summary.topicKey,
            isPrivateTopic: summary.isPrivateTopic,
            lastMessageCall: message.call,
            lastMessageTalk: message.talk,
            lastMessageLocationAsk: message.locationAsk,
            hasUnread: summary.hasUnread,
            lastMessageUnreadable: message.unreadable
        )
    }

    /// The server leaves a deleted message out of the preview, so a delete made on this
    /// phone does the same until the next read brings the older message.
    mutating func clearLastMessage(ifID messageID: UUID) {
        summariesBehindUnsent?.removeAll { $0.lastMessageID == messageID }
        guard let index = summaries.firstIndex(where: { $0.lastMessageID == messageID }) else { return }
        summaries[index] = summaries[index].withoutLastMessage
    }

    /// Call before the user's waiting message takes its chat's preview. Another one of theirs that waits there is
    /// not kept. The server has said nothing about it, so it has no `lastMessageOpened`.
    mutating func keepSummary(behind message: ThreadChatMessage) {
        guard message.isUnsent, let summary = summaries.first(where: { $0.threadID == message.threadID }),
              summary.lastMessageID != nil,
              summary.lastMessageSenderUserID != message.senderUserID || summary.lastMessageOpened != nil
        else { return }
        summariesBehindUnsent = (summariesBehindUnsent ?? []).filter { $0.threadID != summary.threadID } + [summary]
    }

    /// The user took back a message that was waiting to be sent. The server may never have had it, so no
    /// read is sure to bring back the message before it. That is the newest of those `left` in the chat, or
    /// one that only the preview knew about.
    mutating func takeBackLastMessage(_ messageID: UUID, leaving left: [ThreadChatMessage]) {
        let shown = summaries.firstIndex { $0.lastMessageID == messageID }
        clearLastMessage(ifID: messageID)
        guard let index = shown else { return }
        let kept = summariesBehindUnsent?.first { $0.threadID == summaries[index].threadID }
        let previous = left.last { !$0.isDeleted }
        if let kept, let keptAt = kept.lastMessageAt, keptAt > previous?.createdAt ?? .distantPast,
           !left.contains(where: { $0.id == kept.lastMessageID }) {
            summaries[index] = kept
        } else if let previous {
            updateSummary(for: previous)
            if let kept, kept.lastMessageID == previous.id { summaries[index].lastMessageOpened = kept.lastMessageOpened }
        }
    }

    mutating func updateSummary(for send: ThreadChatConfirmedSend) {
        if let summaryIndex = summaries.firstIndex(where: { $0.subject == send.subject }) {
            let summary = summaries[summaryIndex]
            guard !send.isTakenBack, summary.coupleID == send.coupleID, summary.lastMessageID != send.messageID,
                  summary.lastMessageAt.map({ $0 <= send.createdAt }) ?? true else { return }
            summariesBehindUnsent?.removeAll { $0.threadID == summary.threadID }
            summaries[summaryIndex] = ThreadChatSummary(
                threadID: send.threadID,
                coupleID: summary.coupleID,
                subject: send.subject,
                createdAt: summary.createdAt,
                updatedAt: send.createdAt,
                lastMessageID: send.messageID,
                lastMessageAt: send.createdAt,
                lastMessageSenderUserID: send.senderUserID,
                lastMessageBody: send.body,
                lastMessageMediaType: send.mediaType,
                viewerReadThroughAt: summary.viewerReadThroughAt,
                viewerReadThroughMessageID: summary.viewerReadThroughMessageID,
                topicKey: summary.topicKey,
                isPrivateTopic: summary.isPrivateTopic,
                lastMessageOpened: false
            )
        } else {
            let summary = ThreadChatSummary(
                threadID: send.threadID,
                coupleID: send.coupleID,
                subject: send.subject,
                createdAt: send.createdAt,
                updatedAt: send.createdAt,
                lastMessageID: send.messageID,
                lastMessageAt: send.createdAt,
                lastMessageSenderUserID: send.senderUserID,
                lastMessageBody: send.body,
                lastMessageMediaType: send.mediaType,
                lastMessageOpened: false
            )
            summaries.append(send.isTakenBack ? summary.withoutLastMessage : summary)
        }
    }
}

nonisolated extension ThreadChatSummary {
    /// The chat as the server describes one whose newest message was deleted.
    var withoutLastMessage: ThreadChatSummary {
        ThreadChatSummary(
            threadID: threadID,
            coupleID: coupleID,
            subject: subject,
            createdAt: createdAt,
            updatedAt: updatedAt,
            lastMessageID: nil,
            lastMessageAt: nil,
            lastMessageSenderUserID: nil,
            lastMessageBody: nil,
            viewerReadThroughAt: viewerReadThroughAt,
            viewerReadThroughMessageID: viewerReadThroughMessageID,
            topicKey: topicKey,
            isPrivateTopic: isPrivateTopic,
            hasUnread: hasUnread
        )
    }
}
