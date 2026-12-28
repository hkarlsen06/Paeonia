import Foundation
import Testing
@testable import PaeoniaApp

struct QuestionsTabContentTests {
    private let now = TestDailyChallengeIDs.answerDate

    private func question(
        id: UUID = UUID(), questionID: UUID = UUID(), seededAt: Date,
        partnerAnsweredAt: Date, ownAnswered: Bool = true, current: Bool = false, partnerAnswerSeen: Bool = false
    ) -> DailyChallengeQuestion {
        var question = DailyChallengeQuestion(
            id: id, coupleDayID: UUID(), coupleID: TestDailyChallengeIDs.couple,
            localDate: "2026-06-27", effectiveLocalDate: "2026-06-27",
            startsAt: seededAt, endsAt: TestDailyChallengeIDs.endsAt,
            status: .active, questionID: questionID, questionVersionID: UUID(), questionKey: "test",
            prompt: "Question", shortPrompt: "Question", answerKinds: [.text],
            ownAnswer: ownAnswered ? DailyQuestionAnswerSummary(id: UUID(), answeredAt: seededAt) : nil,
            partnerAnswer: DailyQuestionAnswerSummary(id: UUID(), answeredAt: partnerAnsweredAt),
            canViewPartnerAnswer: ownAnswered, ownAnswerDetail: nil, partnerAnswerDetail: nil,
            isCurrentDay: current
        )
        if partnerAnswerSeen { question.partnerAnswerSeenAt = partnerAnsweredAt }
        return question
    }

    private func content(
        current: [DailyChallengeQuestion] = [], history: [DailyChallengeQuestion] = [],
        conversations: [SubjectConversation] = [], messageAt: Date? = nil, unread: Bool = false
    ) -> QuestionsTabContent {
        QuestionsTabContent(
            current: current, topics: [], history: history, conversations: conversations,
            messageDate: { _ in messageAt },
            isNew: { $0.attentionDate(seen: [], unreadMessageAt: unread ? messageAt : nil) != nil }
        )
    }

    @Test func theNewestUnreadMessageWinsEvenWhenItsStoryIsOldest() {
        let old = storyConversation(postedAt: now - 10 * 86_400, isUnread: true)
        let recent = storyConversation(postedAt: now - 600, isUnread: true)
        let summary = ThreadChatSummary(
            threadID: old.summary.threadID, coupleID: old.summary.coupleID, subject: old.summary.subject,
            createdAt: old.summary.createdAt, updatedAt: now, lastMessageID: UUID(), lastMessageAt: now,
            lastMessageSenderUserID: TestDailyChallengeIDs.partnerUser, lastMessageBody: "New reply"
        )
        let oldWithNewMessage = SubjectConversation(subject: old.subject, summary: summary, isUnread: true)

        #expect(content(conversations: [recent, oldWithNewMessage]).waitingForYou.map(\.id)
            == [old.id, recent.id])
    }

    @Test func aPartnerAnswerWaitsWithUnansweredQuestionsUntilSeen() {
        let awaiting = question(seededAt: now - 600, partnerAnsweredAt: now - 300, ownAnswered: false, current: true)
        let toOpen = question(seededAt: now - 600, partnerAnsweredAt: now, current: true)
        var seen = toOpen
        seen.partnerAnswerSeenAt = now + 60
        #expect(content(current: [awaiting, toOpen]).waitingForYou.map(\.id) == [toOpen.id, awaiting.id])
        #expect(content(current: [awaiting, seen]).waitingForYou.map(\.id) == [awaiting.id])
        #expect(content(current: [awaiting, seen]).recent.map(\.id) == [toOpen.id])
    }

    @Test func aRecurringQuestionHasOneConversationCardFromItsNewestRound() {
        let questionID = UUID()
        let oldLateAnswer = question(
            questionID: questionID, seededAt: now - 3 * 86_400, partnerAnsweredAt: now, partnerAnswerSeen: true
        )
        let newestRound = question(
            questionID: questionID, seededAt: now - 86_400, partnerAnsweredAt: now - 600, partnerAnswerSeen: true
        )
        let result = content(history: [oldLateAnswer, newestRound], messageAt: now + 60)

        #expect(result.recent.map(\.id) == [newestRound.id])
        #expect(result.waitingForYou.isEmpty)
    }

    @Test func olderAnsweredQuestionsStayInTheConversationList() {
        let old = question(seededAt: now - 86_400, partnerAnsweredAt: now - 600, partnerAnswerSeen: true)
        #expect(content(history: [old]).waitingForYou.isEmpty)
        #expect(content(history: [old], messageAt: now).recent.map(\.id) == [old.id])
        #expect(content(history: [old], messageAt: now, unread: true).waitingForYou.map(\.id) == [old.id])
    }

    @Test func aLateAnswerToAnOlderRoundDeterminesTheConversationCard() {
        let questionID = UUID()
        let late = question(
            questionID: questionID, seededAt: now - 3 * 86_400, partnerAnsweredAt: now, partnerAnswerSeen: true
        )
        let newerRound = question(
            questionID: questionID, seededAt: now - 86_400, partnerAnsweredAt: now - 600, partnerAnswerSeen: true
        )
        let other = question(seededAt: now - 300, partnerAnsweredAt: now - 60, partnerAnswerSeen: true)
        let result = content(history: [late, newerRound, other])
        #expect(result.recent.map(\.id) == [late.id, other.id])
    }

    @Test func currentReadStateWinsOverAStaleCopyInHistory() {
        let old = question(seededAt: now - 600, partnerAnsweredAt: now, current: true)
        var seen = old
        seen.partnerAnswerSeenAt = now + 60
        let result = content(current: [seen], history: [old])

        #expect(result.waitingForYou.isEmpty)
        #expect(result.recent.map(\.id) == [old.id])
    }

    @Test func aReadMessageKeepsAnOldQuestionAboveNewerAnswers() {
        let old = question(seededAt: now - 10 * 86_400, partnerAnsweredAt: now - 9 * 86_400)
        let newer = question(seededAt: now - 600, partnerAnsweredAt: now - 300)
        let result = QuestionsTabContent(
            current: [], topics: [], history: [newer, old], conversations: [],
            messageDate: { $0.id == old.id ? now : nil }, isNew: { _ in false }
        )
        #expect(result.recent.map(\.id) == [old.id, newer.id])
        #expect(result.waitingForYou.isEmpty)
    }

    @Test func anOlderUnansweredRoundRemainsDiscoverableBesideANewerCompletedRound() {
        let questionID = UUID()
        let waiting = question(questionID: questionID, seededAt: now - 86_400,
                               partnerAnsweredAt: now - 3_600, ownAnswered: false)
        let answered = question(questionID: questionID, seededAt: now - 600, partnerAnsweredAt: now)
        let result = content(current: [waiting, answered])
        #expect(result.waitingForYou.map(\.id) == [waiting.id])
        #expect(result.recent.isEmpty)
    }

    @Test func answerPreviewsNeverExposeAnUnrevealedPartnerAnswer() {
        let revealed = previewHistoryQuestion(
            localDate: "2026-06-27", prompt: "Question", ownText: "My answer", partnerText: "Private answer"
        )
        var question = DailyChallengeQuestion(
            id: revealed.id, coupleDayID: revealed.coupleDayID, coupleID: revealed.coupleID,
            localDate: revealed.localDate, effectiveLocalDate: revealed.effectiveLocalDate,
            startsAt: revealed.startsAt, endsAt: revealed.endsAt, status: revealed.status,
            questionID: revealed.questionID, questionVersionID: revealed.questionVersionID,
            questionKey: revealed.questionKey, prompt: revealed.prompt, shortPrompt: revealed.shortPrompt,
            answerKinds: revealed.answerKinds, ownAnswer: revealed.ownAnswer, partnerAnswer: revealed.partnerAnswer,
            canViewPartnerAnswer: false, ownAnswerDetail: revealed.ownAnswerDetail,
            partnerAnswerDetail: revealed.partnerAnswerDetail, isCurrentDay: false
        )
        let participants = DailyChallengeParticipants(partnerDisplayName: "Robin")
        let ownPreview = question.answerPreview(participants: participants, seen: [])
        #expect(ownPreview?.body == "My answer")
        #expect(ownPreview?.isSealed == false)
        question.ownAnswer = nil
        question.ownAnswerDetail = nil
        #expect(question.answerPreview(participants: participants, seen: []) == nil)
    }

    @Test func aRevealedPartnerAnswerStaysSealedUntilItIsSeen() throws {
        let revealed = previewHistoryQuestion(
            localDate: "2026-06-27", prompt: "Question", ownText: "My answer", partnerText: "Private answer"
        )
        func question(own: Bool, partner: Bool) -> DailyChallengeQuestion {
            DailyChallengeQuestion(
                id: revealed.id, coupleDayID: revealed.coupleDayID, coupleID: revealed.coupleID,
                localDate: revealed.localDate, effectiveLocalDate: revealed.effectiveLocalDate,
                startsAt: revealed.startsAt, endsAt: revealed.endsAt, status: revealed.status,
                questionID: revealed.questionID, questionVersionID: revealed.questionVersionID,
                questionKey: revealed.questionKey, prompt: revealed.prompt, shortPrompt: revealed.shortPrompt,
                answerKinds: revealed.answerKinds, ownAnswer: revealed.ownAnswer,
                partnerAnswer: revealed.partnerAnswer, canViewPartnerAnswer: true,
                ownAnswerDetail: own ? revealed.ownAnswerDetail : nil,
                partnerAnswerDetail: partner ? revealed.partnerAnswerDetail : nil, isCurrentDay: true
            )
        }
        let participants = DailyChallengeParticipants(partnerDisplayName: "Robin")
        let partnerOnly = question(own: false, partner: true)

        let unseen = try #require(partnerOnly.answerPreview(participants: participants, seen: []))
        #expect(!unseen.isOwn)
        #expect(unseen.sender == "Robin")
        #expect(unseen.body == "Private answer")
        #expect(unseen.isSealed)

        let seen = try #require(partnerOnly.answerPreview(participants: participants, seen: [partnerOnly.id]))
        #expect(!seen.isSealed)

        let own = try #require(question(own: true, partner: false).answerPreview(participants: participants, seen: []))
        #expect(own.isOwn)
        #expect(own.body == "My answer")
        #expect(!own.isSealed)
    }

    /// The card shows the same icon for an answer as for a message.
    @Test func anAnswerShowsWhoSentItAndWhetherItWasSeen() throws {
        let participants = DailyChallengeParticipants(partnerDisplayName: "Robin")
        func question(partnerDelay: TimeInterval, seen: Bool = true) -> DailyChallengeQuestion {
            previewHistoryQuestion(
                localDate: "2026-06-27", prompt: "Question", ownText: "Mine", partnerText: "Theirs",
                partnerAnswerDelay: partnerDelay, partnerAnswerSeen: seen
            )
        }
        func status(_ question: DailyChallengeQuestion, hasUnreadChat: Bool = false) throws -> ThreadChatStatus? {
            let preview = question.answerPreview(participants: participants, seen: [], hasUnreadChat: hasUnreadChat)
            return try #require(preview).status
        }
        // The user answered last.
        var mine = question(partnerDelay: -60)
        #expect(try status(mine) == .sent)
        #expect(try status(mine, hasUnreadChat: true) == nil)
        #expect(try status(question(partnerDelay: -60, seen: false)) == nil)
        mine.ownAnswerSeenByPartnerAt = now
        #expect(try status(mine) == .opened)

        // The partner has not answered yet.
        let waiting = DailyChallengeQuestion(
            id: UUID(), coupleDayID: UUID(), coupleID: mine.coupleID, localDate: mine.localDate,
            effectiveLocalDate: mine.effectiveLocalDate, startsAt: mine.startsAt, endsAt: mine.endsAt,
            status: .active, questionID: UUID(), questionVersionID: UUID(), questionKey: "test",
            prompt: "Question", shortPrompt: "Question", answerKinds: [.text], ownAnswer: mine.ownAnswer,
            partnerAnswer: nil, canViewPartnerAnswer: false, ownAnswerDetail: mine.ownAnswerDetail,
            partnerAnswerDetail: nil, isCurrentDay: true
        )
        #expect(try status(waiting) == .sent)

        // The partner answered last. That they saw the user's answer says nothing here.
        var theirs = question(partnerDelay: 60, seen: false)
        theirs.ownAnswerSeenByPartnerAt = now
        #expect(try status(theirs) == .received)
        theirs.partnerAnswerSeenAt = now
        #expect(try status(theirs) == .read)
    }

    @MainActor
    @Test func aMessageNewerThanTheAnswersKeepsItsOwnState() async throws {
        let viewModel = DailyChallengeViewModel(
            service: PreviewDailyChallengeService(), draftStore: InMemoryDailyChallengeDraftStore(),
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        var question = previewHistoryQuestion(
            localDate: "2026-06-27", prompt: "Question", ownText: "Mine", partnerText: "Theirs", partnerAnswerDelay: -60
        )
        await viewModel.configure(participants: DailyChallengeParticipants(
            currentUserID: TestDailyChallengeIDs.currentUser, coupleID: question.coupleID
        ))
        question.ownAnswerSeenByPartnerAt = now
        #expect(viewModel.conversationPreview(for: question)?.status == .opened)

        let sentAt = question.latestAnswerDate.addingTimeInterval(60)
        var chat = ThreadChatSummary(
            threadID: UUID(), coupleID: question.coupleID, subject: .question(question.questionID),
            createdAt: sentAt, updatedAt: sentAt, lastMessageID: UUID(), lastMessageAt: sentAt,
            lastMessageSenderUserID: TestDailyChallengeIDs.currentUser, lastMessageBody: "Hi"
        )
        chat.lastMessageOpened = false
        viewModel.applyThreadSummaries([chat])
        let preview = try #require(viewModel.conversationPreview(for: question))
        #expect(preview.status == .sent)
        #expect(!preview.isAnswer)
    }
}
