import Foundation

/// What the question card on Us shows once both have answered today's question and this person
/// has opened the partner's answer: that answer, until tomorrow's question, and under it at most
/// one line about what has happened since.
///
/// There is no value for an answer that is still sealed, a topic question or an answer from a
/// private topic, so the card has nothing to show by mistake.
nonisolated struct DailyQuestionExchange: Equatable, Sendable {
    enum Medium: Equatable, Sendable {
        case words, photo, voice, video

        /// What stands in for something the card names but never shows or plays.
        var label: String? {
            switch self {
            case .words: nil
            case .photo: String(localized: .dailyChatPhotoPreview)
            case .voice: String(localized: .dailyChatVoicePreview)
            case .video: String(localized: .mediaVideoLabel)
            }
        }
    }

    /// An answer or a message as the card says it.
    nonisolated struct Line: Equatable, Sendable {
        var medium = Medium.words
        /// The written words, or the choice. Nil for a photo, video or recording without any.
        var words: String?
        /// This phone can't open it, so `words` says that instead.
        var isUnavailable = false

        /// The line in words alone, for one row of text and for VoiceOver.
        var text: String {
            [medium.label, words].compactMap(\.self).joined(separator: "\n")
        }
    }

    /// The one line under the answer. It says a single thing, so the card never becomes a chat.
    enum Since: Equatable, Sendable {
        /// This person has not answered back, so there is no line.
        case nothing
        case reacted(String)
        case wrote(String)
        /// The message never went out. The chat has the button that sends it again.
        case notSent
        /// A message from the partner until this person has read it. After that it stays in the chat:
        /// an answer is to a harmless question, but a message can say anything.
        case partnerWrote(Line)
    }

    let shortPrompt: String
    let answerID: UUID
    /// The partner's answer.
    let answer: Line
    /// The partner's reaction to this person's answer.
    let partnerReaction: String?
    let since: Since

    var hasUnreadMessage: Bool {
        if case .partnerWrote = since { true } else { false }
    }
}

nonisolated extension DailyQuestionExchange {
    /// What this phone knows about the question's chat.
    struct Chat {
        var summary: ThreadChatSummary?
        var isUnread = false
        /// The messages kept on this phone, oldest first, with the ones still sending.
        var messages: [ThreadChatMessage] = []
        var reactions: [ThreadChatItemID: [EmojiReaction]] = [:]
    }

    init?(question: DailyChallengeQuestion, participants: DailyChallengeParticipants, seen: Set<UUID>, chat: Chat) {
        guard question.isCurrentDay, !question.isTopicQuestion,
              chat.summary?.topicKey == nil, chat.summary?.isPrivateTopic != true,
              question.hasOwnAnswer, question.hasRevealedPartnerAnswer, !question.hasNewPartnerAnswer(seen: seen),
              let me = participants.currentUserID,
              let answer = question.partnerAnswerDetail, answer.canViewAnswer
        else { return nil }

        let own = chat.reactions[.answer(answer.answerID)]?.first { $0.userID == me }?.emoji
        shortPrompt = question.cardPrompt
        answerID = answer.answerID
        self.answer = Line(answer: answer, question: question, participants: participants)
        partnerReaction = question.ownAnswer.flatMap { mine in
            chat.reactions[.answer(mine.id)]?.first { $0.userID != me }?.emoji
        }
        since = Self.newestMessage(in: chat, since: question.latestAnswerDate, me: me)
            ?? own.map(Since.reacted) ?? .nothing
    }

    /// The summary says who wrote last, because it follows the server. It holds the newest message
    /// only, so whether this person has written back comes from the messages.
    ///
    /// A couple has one chat for all the days of a question, so a message from before `start` is
    /// not part of today's exchange.
    private static func newestMessage(in chat: Chat, since start: Date, me: UUID) -> Since? {
        let newest = chat.summary.flatMap { summary in
            summary.lastMessageID != nil && (summary.lastMessageAt ?? .distantPast) >= start ? summary : nil
        }
        let mine = chat.messages.filter { $0.senderUserID == me && !$0.isDeleted && $0.createdAt >= start }
        // The summary hears of this person's own message a moment after the send, or never when the
        // send failed.
        let unlisted = mine.last { message in
            guard !message.isUnsent, let summary = chat.summary else { return true }
            return message.createdAt > summary.updatedAt && !chat.isUnread
        }
        if let unlisted, unlisted.createdAt >= newest?.lastMessageAt ?? .distantPast { return Since(own: unlisted) }
        if let newest {
            if newest.lastMessageSenderUserID == me { return newest.lastMessagePreview.map(Since.wrote) }
            if chat.isUnread { return .partnerWrote(Line(newestIn: newest)) }
            // Read, so the card says what it would have said without it.
            return mine.last.map(Since.init(own:))
        }
        // The chat's newest message was taken back. If that happened on another device, this phone's
        // newest copy may be the one, so it doesn't count.
        let maybeGone = chat.messages.last { !$0.isUnsent }?.id
        return mine.last { $0.isUnsent || $0.id != maybeGone }.map(Since.init(own:))
    }
}

nonisolated extension DailyQuestionExchange.Chat {
    /// This phone can't tell what came before the chat's newest message, because it was read or
    /// taken back on another device and never opened here.
    func lacksEarlierMessages(since start: Date, me: UUID) -> Bool {
        guard let summary, !isUnread, summary.lastMessageSenderUserID != me else { return false }
        guard let newest = summary.lastMessageID else {
            return summary.updatedAt >= start && messages.last { !$0.isUnsent }?.isDeleted != true
        }
        return (summary.lastMessageAt ?? .distantPast) >= start && !messages.contains { $0.id == newest }
    }
}

private nonisolated extension DailyQuestionExchange.Since {
    init(own message: ThreadChatMessage) {
        let line = DailyQuestionExchange.Line(
            medium: .init(mediaType: message.summaryMediaType), words: message.body.trimmedNonEmpty
        )
        self = message.delivery == .failed ? .notSent : .wrote(line.text)
    }
}

private nonisolated extension DailyQuestionExchange.Line {
    /// The partner's answer. A choice comes first and any words about it follow.
    init(
        answer: DailyQuestionAnswerDetail, question: DailyChallengeQuestion, participants: DailyChallengeParticipants
    ) {
        guard answer.unreadable != true else {
            self.init(words: String(localized: .dailyAnswerUnavailableHere), isUnavailable: true)
            return
        }
        let choice = answer.selectedOptionLabel?.trimmedNonEmpty
            ?? answer.selectedUserID.map(participants.name(for:))
        let words = [choice, answer.textBody?.trimmedNonEmpty].compactMap(\.self)
        self.init(
            medium: answer.hasMedia ? (question.mediaAnswerKind == .voice ? .voice : .photo) : .words,
            words: words.isEmpty ? nil : words.joined(separator: "\n")
        )
    }

    init(newestIn summary: ThreadChatSummary) {
        guard summary.lastMessageUnreadable != true else {
            self.init(words: String(localized: .chatsMessageUnavailableHere), isUnavailable: true)
            return
        }
        let words = summary.lastMessageBody?.trimmedNonEmpty
        // A message without words has a file, as in `lastMessagePreview`.
        let mediaType = summary.lastMessageMediaType ?? (words == nil ? "image" : nil)
        self.init(medium: .init(mediaType: mediaType), words: words)
    }
}

private nonisolated extension DailyQuestionExchange.Medium {
    /// The server's name for a message's first file.
    init(mediaType: String?) {
        switch mediaType {
        case nil: self = .words
        case "voice": self = .voice
        case "video": self = .video
        default: self = .photo
        }
    }
}
