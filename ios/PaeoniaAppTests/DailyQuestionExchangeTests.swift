import Foundation
import Testing
@testable import PaeoniaApp

/// What the question card on Us may show of today's exchange.
struct DailyQuestionExchangeTests {
    private static let me = TestDailyChallengeIDs.currentUser
    private static let partner = TestDailyChallengeIDs.partnerUser
    private static let answeredAt = TestDailyChallengeIDs.answerDate
    private static let secretWords = "I think about your hands."

    private let partnerAnswerID = UUID()

    @Test func aFractionalAvatarWidthCannotKeepTheNoteMeasuringForever() {
        let note = DailyNoteTextLayout(maxWidth: 276, maxLines: 4, lineHeight: 26, widestWord: 80.5)
        var measured: Set<CGFloat> = []
        let width = note.fittingWidth(for: CGSize(width: 124, height: 52)) { candidate in
            guard measured.insert(candidate).inserted else {
                Issue.record("The note measured the same width twice")
                return .infinity
            }
            return candidate >= 81 ? 52 : 78
        }
        #expect(width == 81)
    }

    /// Both have answered today, the partner last.
    private func question(
        hasOwn: Bool = true, canView: Bool = true, isCurrentDay: Bool = true, topicKey: String? = nil
    ) throws -> DailyChallengeQuestion {
        let ownAnswerID = UUID()
        var row = dailyQuestionRow(
            ownAnswerID: hasOwn ? ownAnswerID : nil,
            ownAnsweredAt: hasOwn ? Self.answeredAt.addingTimeInterval(-600) : nil,
            partnerAnswerID: partnerAnswerID, partnerAnsweredAt: Self.answeredAt,
            canViewPartnerAnswer: canView, isCurrentDay: isCurrentDay
        )
        row.topicKey = topicKey
        return try #require(DailyChallengeQuestion.list(
            rows: [row],
            answerDetails: [
                dailyAnswerDetail(answerID: ownAnswerID, isOwnAnswer: true, textBody: "Your coat in the hall."),
                dailyAnswerDetail(
                    answerUserID: Self.partner, answerID: partnerAnswerID, isOwnAnswer: false,
                    canViewAnswer: canView, textBody: canView ? Self.secretWords : nil
                ),
            ],
            locale: Locale(identifier: "en_US")
        ).first)
    }

    private func exchange(
        _ question: DailyChallengeQuestion, isSeen: Bool = true, chat: DailyQuestionExchange.Chat = .init()
    ) -> DailyQuestionExchange? {
        DailyQuestionExchange(
            question: question,
            participants: DailyChallengeParticipants(currentUserID: Self.me, partnerUserID: Self.partner),
            seen: isSeen ? [question.id] : [],
            chat: chat
        )
    }

    private func summary(
        _ body: String?, by sender: UUID, after seconds: TimeInterval, updatedAfter: TimeInterval? = nil,
        topicKey: String? = nil, isPrivateTopic: Bool? = nil
    ) -> ThreadChatSummary {
        let sentAt = Self.answeredAt.addingTimeInterval(seconds)
        return ThreadChatSummary(
            threadID: UUID(), coupleID: TestDailyChallengeIDs.couple, subject: .question(UUID()),
            createdAt: sentAt, updatedAt: updatedAfter.map(Self.answeredAt.addingTimeInterval) ?? sentAt,
            lastMessageID: body == nil ? nil : UUID(),
            lastMessageAt: body == nil ? nil : sentAt, lastMessageSenderUserID: body == nil ? nil : sender,
            lastMessageBody: body, topicKey: topicKey, isPrivateTopic: isPrivateTopic
        )
    }

    private func message(
        _ body: String, by sender: UUID, after seconds: TimeInterval, delivery: ThreadChatDelivery
    ) -> ThreadChatMessage {
        ThreadChatMessage(
            id: UUID(), threadID: UUID(), subjectID: UUID(), senderUserID: sender, body: body,
            createdAt: Self.answeredAt.addingTimeInterval(seconds), clientOperationID: UUID(), delivery: delivery
        )
    }

    @Test func showsOnlyAnOpenedAnswerToTodaysSharedQuestion() throws {
        #expect(try exchange(question())?.answer.words == Self.secretWords)

        // Not opened yet, and not answered yet, even with the partner's words on the phone.
        #expect(try exchange(question(), isSeen: false) == nil)
        #expect(try exchange(question(hasOwn: false)) == nil)
        #expect(try exchange(question(canView: false)) == nil)
        #expect(try exchange(question(isCurrentDay: false)) == nil)
        #expect(try exchange(question(topicKey: "flirt")) == nil)
        for chat in [
            summary("Later", by: Self.partner, after: 60, topicKey: "flirt"),
            summary("Later", by: Self.partner, after: 60, isPrivateTopic: true),
        ] {
            #expect(try exchange(question(), chat: .init(summary: chat)) == nil)
        }
    }

    /// The answer stays all day, whatever is said under it.
    @Test func saysWhoeverWroteLastUnderTheAnswer() throws {
        let theirs = try #require(exchange(question(), chat: .init(
            summary: summary("Tell me tonight", by: Self.partner, after: 60), isUnread: true
        )))
        #expect(theirs.answer.words == Self.secretWords)
        #expect(theirs.since == .partnerWrote(.init(words: "Tell me tonight")))
        #expect(theirs.hasUnreadMessage)

        let mine = try #require(exchange(
            question(), chat: .init(summary: summary("Mine too", by: Self.me, after: 60))
        ))
        #expect(mine.answer.words == Self.secretWords)
        #expect(mine.since == .wrote("Mine too"))
    }

    /// A message can say anything, so it leaves Us once it is read. The row goes back to what it
    /// would have said without it.
    @Test func aReadMessageIsNotOnTheCard() throws {
        let mine = message("Mine too", by: Self.me, after: 60, delivery: .sent)
        let theirs = message("Why don't you answer?", by: Self.partner, after: 120, delivery: .sent)
        let read = summary(of: theirs)
        let heart = [ThreadChatItemID.answer(partnerAnswerID): [EmojiReaction(userID: Self.me, emoji: "❤️")]]

        #expect(try exchange(question(), chat: .init(summary: read, messages: [mine, theirs]))?.since
            == .wrote("Mine too"))
        #expect(try exchange(question(), chat: .init(summary: read, messages: [theirs], reactions: heart))?.since
            == .reacted("❤️"))
        #expect(try exchange(question(), chat: .init(summary: read, messages: [theirs]))?.since
            == .nothing)
    }

    /// The chat was read on another device, so this phone's list ends before the newest message.
    @Test func whatThisPhoneHasStillSaysThatIHaveWritten() throws {
        let mine = message("Mine too", by: Self.me, after: 60, delivery: .sent)
        let theirs = message("Why don't you answer?", by: Self.partner, after: 120, delivery: .sent)
        let short = DailyQuestionExchange.Chat(summary: summary(of: theirs), messages: [mine])
        #expect(try exchange(question(), chat: short)?.since == .wrote("Mine too"))
        #expect(short.lacksEarlierMessages(since: Self.answeredAt, me: Self.me))

        var whole = short
        whole.messages.append(theirs)
        #expect(!whole.lacksEarlierMessages(since: Self.answeredAt, me: Self.me))
        // An unread message is on the card itself, so nothing before it matters yet.
        whole = short
        whole.isUnread = true
        #expect(!whole.lacksEarlierMessages(since: Self.answeredAt, me: Self.me))
    }

    /// A couple has one chat for every day a question comes back.
    @Test func leavesOutMessagesFromBeforeBothAnswered() throws {
        for sender in [Self.me, Self.partner] {
            let old = message("From last spring", by: sender, after: -86_400, delivery: .sent)
            let exchange = try #require(exchange(question(), chat: .init(summary: summary(of: old), messages: [old])))
            #expect(exchange.answer.words == Self.secretWords)
            #expect(exchange.since == .nothing)
        }
    }

    /// The summary holds nothing once the newest message is taken back, so what came before it
    /// has to come from the messages.
    @Test func forgetsOnlyTheMessageThatWasTakenBack() throws {
        let mine = message("Mine too", by: Self.me, after: 60, delivery: .sent)
        var gone = message("", by: Self.me, after: 120, delivery: .sent)
        gone.deletedAt = Self.answeredAt.addingTimeInterval(130)
        let emptied = summary(nil, by: Self.me, after: 0, updatedAfter: 130)
        #expect(try exchange(question(), chat: .init(summary: emptied, messages: [mine, gone]))?.since
            == .wrote("Mine too"))

        // Taken back on the partner's phone, and this one still has a copy.
        let theirs = message("Forget I said that", by: Self.partner, after: 120, delivery: .sent)
        #expect(try exchange(question(), chat: .init(summary: emptied, messages: [mine, theirs]))?.since
            == .wrote("Mine too"))
        #expect(try exchange(question(), chat: .init(summary: emptied, messages: [theirs]))?.since
            == .nothing)
    }

    @Test func saysWhenMyReplyHasNotGoneOut() throws {
        let failed = message("Mine too", by: Self.me, after: 120, delivery: .failed)
        let theirs = summary("Tell me tonight", by: Self.partner, after: 60)
        #expect(try exchange(question(), chat: .init(summary: theirs, messages: [failed]))?.since == .notSent)

        // Their newer message comes first until it is read.
        let newer = summary("Never mind", by: Self.partner, after: 180)
        #expect(try exchange(question(), chat: .init(summary: newer, isUnread: true, messages: [failed]))?.since
            == .partnerWrote(.init(words: "Never mind")))
        #expect(try exchange(question(), chat: .init(summary: newer, messages: [failed]))?.since == .notSent)
    }

    /// The chat list hears of a sent message a moment after the chat does.
    @Test func keepsMyReplyWhileTheChatListCatchesUp() throws {
        let sent = message("Mine too", by: Self.me, after: 120, delivery: .sent)
        let older = summary("Tell me tonight", by: Self.partner, after: 60)
        #expect(try exchange(question(), chat: .init(summary: older, messages: [sent]))?.since == .wrote("Mine too"))

        // Taken back on another phone, so the list has moved on without it.
        let emptied = summary(nil, by: Self.me, after: 0, updatedAfter: 180)
        #expect(try exchange(question(), chat: .init(summary: emptied, messages: [sent]))?.since
            == .nothing)
    }

    private func summary(of message: ThreadChatMessage) -> ThreadChatSummary {
        ThreadChatSummary(
            threadID: UUID(), coupleID: TestDailyChallengeIDs.couple, subject: .question(UUID()),
            createdAt: message.createdAt, updatedAt: message.createdAt, lastMessageID: message.id,
            lastMessageAt: message.createdAt, lastMessageSenderUserID: message.senderUserID,
            lastMessageBody: message.body
        )
    }
}
