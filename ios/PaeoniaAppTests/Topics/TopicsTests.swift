import Foundation
import Testing
@testable import PaeoniaApp

private enum TopicIDs {
    static let me = TestDailyChallengeIDs.currentUser
    static let partner = TestDailyChallengeIDs.partnerUser
    static let couple = TestDailyChallengeIDs.couple
    static let collection = dailyFixedUUID("66666666-6666-6666-6666-666666666666")
    static let startedQuestion = dailyFixedUUID("77777777-7777-7777-7777-777777777777")
    static let freshQuestion = dailyFixedUUID("88888888-8888-8888-8888-888888888888")
    static let partnerAnswer = dailyFixedUUID("99999999-9999-9999-9999-999999999999")
    static let version = dailyFixedUUID("aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa")
}

private func summaryJSON(
    key: String = "travel_and_places",
    isPrivate: Bool = false,
    total: Int = 2,
    together: Int = 0,
    forYou: Int = 1
) -> String {
    """
    {"topic_key":"\(key)","collection_id":"\(TopicIDs.collection)","sort_order":4,
     "private":\(isPrivate),"title_en":"Travel and places","subtitle_en":"Where you've been.",
     "title_nb":"Reiser og steder","subtitle_nb":"Hvor du har vært.",
     "total_count":\(total),"together_count":\(together),"for_you_count":\(forYou),
     "waiting_for_partner_count":0}
    """
}

/// One question the partner started and answered, and one nobody has started.
private func detailJSON() -> String {
    let instance = TopicInstanceID.make(coupleID: TopicIDs.couple, questionID: TopicIDs.startedQuestion)
    let started = """
    {"question_id":"\(TopicIDs.startedQuestion)","question_key":"travel_best_view",
     "question_version_id":"\(TopicIDs.version)","sort_order":1,
     "prompt_en":"Best view?","short_prompt_en":"The best view",
     "prompt_nb":"Fineste utsikt?","short_prompt_nb":"Den fineste utsikten",
     "answer_kinds":["photo","text"],"is_skipped":false,
     "row":{"couple_day_id":"\(TestDailyChallengeIDs.coupleDay)","couple_id":"\(TopicIDs.couple)",
            "local_date":"2026-10-18","starts_at":"2026-10-18T00:00:00.000Z",
            "ends_at":"2026-10-19T00:00:00.000Z","instance_id":"\(instance)",
            "instance_status":"active",
            "question_id":"\(TopicIDs.startedQuestion)","question_version_id":"\(TopicIDs.version)",
            "question_key":"travel_best_view","prompt_en":"Best view?","short_prompt_en":"The best view",
            "prompt_nb":"Fineste utsikt?","short_prompt_nb":"Den fineste utsikten",
            "answer_kinds":["photo","text"],"own_answer_id":null,"own_answered_at":null,
            "partner_answer_id":"\(TopicIDs.partnerAnswer)",
            "partner_answered_at":"2026-10-18T10:00:00.000Z","can_view_partner_answer":false,
            "is_current_day":false,"topic_key":"travel_and_places","chat_available":false}}
    """
    let fresh = """
    {"question_id":"\(TopicIDs.freshQuestion)","question_key":"travel_best_souvenir",
     "question_version_id":"\(TopicIDs.version)","sort_order":2,
     "prompt_en":"Best souvenir?","short_prompt_en":"The best souvenir",
     "prompt_nb":"Beste suvenir?","short_prompt_nb":"Den beste suveniren",
     "answer_kinds":["text"],"is_skipped":false,"row":null}
    """
    return #"{"topic":\#(summaryJSON()),"questions":[\#(started),\#(fresh)],"answer_details":[]}"#
}

private func decode<T: Decodable>(_ type: T.Type, _ json: String) throws -> T {
    try PaeoniaConvexClient.decoder.decode(type, from: Data(json.utf8))
}

private func items(locale: Locale = Locale(identifier: "en")) throws -> [TopicQuestionItem] {
    TopicQuestionItem.items(
        from: try decode(RemoteTopicDetail.self, detailJSON()),
        coupleID: TopicIDs.couple,
        locale: locale
    )
}

struct TopicModelTests {
    @Test func instanceIDIsTheSameOnBothPhonesAndAValidUUID() {
        let first = TopicInstanceID.make(coupleID: TopicIDs.couple, questionID: TopicIDs.freshQuestion)
        let second = TopicInstanceID.make(coupleID: TopicIDs.couple, questionID: TopicIDs.freshQuestion)
        let other = TopicInstanceID.make(coupleID: TopicIDs.couple, questionID: TopicIDs.startedQuestion)
        #expect(first == second)
        #expect(first != other)
        let text = first.uuidString.lowercased()
        #expect(Array(text)[14] == "5")
        #expect("89ab".contains(Array(text)[19]))
    }

    @Test func itemsUseTheStartedRowOrAnUnstartedQuestionUnderTheSharedID() throws {
        let built = try items()
        #expect(built.count == 2)
        let started = try #require(built.first { $0.question.questionID == TopicIDs.startedQuestion })
        #expect(started.question.hasPartnerAnswer)
        #expect(started.question.topicKey == "travel_and_places")
        let fresh = try #require(built.first { $0.question.questionID == TopicIDs.freshQuestion })
        #expect(fresh.id == TopicInstanceID.make(coupleID: TopicIDs.couple, questionID: TopicIDs.freshQuestion))
        #expect(fresh.question.isTopicQuestion)
        #expect(fresh.question.isAvailableToAnswer)
        #expect(fresh.question.shortPrompt == "The best souvenir")
    }

    @Test func stateFollowsWhoAnswered() throws {
        let built = try items()
        let started = try #require(built.first { $0.question.questionID == TopicIDs.startedQuestion })
        let fresh = try #require(built.first { $0.question.questionID == TopicIDs.freshQuestion })
        #expect(started.state(isSending: false) == .forYou)
        #expect(started.state(isSending: true) == .together)
        #expect(fresh.state(isSending: false) == .upNext)
        #expect(fresh.state(isSending: true) == .waitingForPartner)
        let skipped = TopicQuestionItem(question: fresh.question, sortOrder: 2, isSkipped: true)
        #expect(skipped.state(isSending: false) == .skipped)
    }

    @Test func outstandingTopicRowsFollowActivityTimeInsteadOfAnswerState() throws {
        let built = try items()
        let started = try #require(built.first { $0.question.questionID == TopicIDs.startedQuestion })
        let other = TopicQuestionItem(
            question: previewHistoryQuestion(
                localDate: "2026-10-18", prompt: "Another question", ownText: "Mine", partnerText: "Theirs"
            ),
            sortOrder: 2, isSkipped: false
        )
        let time = Date(timeIntervalSince1970: 1_792_320_000)
        let sections = TopicSections(
            items: [other, started], isSending: { _ in false },
            hasNewFromPartner: { $0.id == other.id },
            attentionDate: { $0.id == started.id ? time : time - 60 }
        )
        #expect(sections.waiting.map(\.id) == [started.id, other.id])
    }

    @Test func aPartnerAnswerNotOpenedYetWaitsOnTopButIsNotAnsweredAgain() throws {
        let built = try items()
        let started = try #require(built.first { $0.question.questionID == TopicIDs.startedQuestion })
        let fresh = try #require(built.first { $0.question.questionID == TopicIDs.freshQuestion })
        // Sending counts as answered, so both have answered the started question.
        let sections = TopicSections(
            items: built,
            isSending: { $0 == started.id },
            hasNewFromPartner: { $0.id == started.id }
        )
        #expect(sections.newFromPartner.map(\.id) == [started.id])
        #expect(sections.together.isEmpty)
        #expect(sections.waiting.map(\.id) == [started.id])
        #expect(sections.nextToAnswer?.id == fresh.id)
    }
}

struct TopicsHookTests {
    private func summary(_ key: String, isPrivate: Bool = false, forYou: Int) throws -> TopicSummary {
        let json = summaryJSON(key: key, isPrivate: isPrivate, forYou: forYou)
        return TopicSummary(try decode(RemoteTopicSummary.self, json))
    }

    private func chat(topicKey: String?, isPrivate: Bool) -> ThreadChatSummary {
        ThreadChatSummary(
            threadID: UUID(), coupleID: TopicIDs.couple, subject: .question(UUID()),
            createdAt: Date(), updatedAt: Date(),
            lastMessageID: UUID(), lastMessageAt: Date(), lastMessageSenderUserID: TopicIDs.partner,
            lastMessageBody: "hi", topicKey: topicKey, isPrivateTopic: isPrivate
        )
    }

    @Test func namesTheOneTopicWithAnswers() throws {
        let overview = [try summary("travel_and_places", forYou: 2)]
        let hook = TopicsHook.make(overview: overview, unreadTopicChats: [], partnerName: "Robin")
        #expect(hook == .answeredIn(partner: "Robin", count: 2, topic: overview[0].title))
    }

    @Test func neverNamesAPrivateTopic() throws {
        let overview = [try summary("flirt", isPrivate: true, forYou: 1)]
        let hook = TopicsHook.make(overview: overview, unreadTopicChats: [], partnerName: "Robin")
        #expect(hook == .answeredForYou(partner: "Robin", count: 1))
        let chatHook = TopicsHook.make(
            overview: [try summary("flirt", isPrivate: true, forYou: 0)],
            unreadTopicChats: [chat(topicKey: "flirt", isPrivate: true)],
            partnerName: "Robin"
        )
        #expect(chatHook == .messageFrom(partner: "Robin"))
    }
}

struct TopicAnswerQueueTests {
    @MainActor
    @Test func aTopicAnswerGoesToTheTopicMutation() async throws {
        let gateway = RecordingDailyChallengeGateway()
        let handler = DailySubmitAnswerPendingOperationHandler(
            mediaUploadService: RecordingMediaUploadService(assetID: UUID()),
            gateway: gateway,
            mediaDraftStore: InMemoryDailyAnswerMediaDraftStore()
        )
        let instanceID = TopicInstanceID.make(coupleID: TopicIDs.couple, questionID: TopicIDs.freshQuestion)
        let payload = DailySubmitAnswerOperationPayload(
            instanceID: instanceID,
            answerID: UUID(),
            content: .text("The view from the ferry"),
            topicQuestionID: TopicIDs.freshQuestion
        )
        let result = try await handler.send(
            dailyPendingSnapshot(requestData: try JSONEncoder().encode(payload)),
            context: dailyChallengeSyncContext()
        )
        #expect(result == .succeeded)
        let sent = await gateway.submittedTopicAnswers
        #expect(sent.count == 1)
        #expect(sent.first?.questionID == TopicIDs.freshQuestion)
        #expect(sent.first?.instanceID == instanceID)
    }
}

// MARK: - View model

private actor StubTopicsGateway: TopicsGateway {
    var overview: RemoteTopicsOverview
    var detail: RemoteTopicDetail
    var skipError: (any Error)?
    private(set) var skipCalls: [(UUID, Bool)] = []

    init(overview: RemoteTopicsOverview, detail: RemoteTopicDetail) {
        self.overview = overview
        self.detail = detail
    }

    func failSkips(with error: any Error) { skipError = error }
    func setOverview(_ value: RemoteTopicsOverview) { overview = value }

    func loadOverview() -> RemoteTopicsOverview { overview }
    func loadTopic(key _: String) -> RemoteTopicDetail { detail }
    func setSkipped(questionID: UUID, skipped: Bool) throws {
        skipCalls.append((questionID, skipped))
        if let skipError { throw skipError }
    }
    func setPrivateTopicsConsent(_: Bool, notice _: String) {}
    nonisolated func topicUpdates(key _: String) -> AsyncStream<RemoteTopicDetail> { AsyncStream { $0.finish() } }
}

private actor InMemoryTopicsCache: TopicsCaching {
    private var documents: [UUID: TopicsCacheDocument] = [:]
    func document(ownerUserID: UUID) -> TopicsCacheDocument { documents[ownerUserID] ?? TopicsCacheDocument() }
    func saveOverview(_ overview: RemoteTopicsOverview, ownerUserID: UUID) {
        documents[ownerUserID, default: .init()].overview = overview
    }
    func saveDetail(_ detail: RemoteTopicDetail, ownerUserID: UUID) {
        documents[ownerUserID, default: .init()].details[detail.topic.topicKey] = detail
    }
    func removeDetail(topicKey: String, ownerUserID: UUID) {
        documents[ownerUserID, default: .init()].details[topicKey] = nil
    }
    func markSeen(_ questionIDs: Set<UUID>, topicKey: String, ownerUserID: UUID) {
        documents[ownerUserID, default: .init()].seenQuestionIDs[topicKey, default: []].formUnion(questionIDs)
    }
    func markCelebrated(topicKey: String, ownerUserID: UUID) {
        documents[ownerUserID, default: .init()].celebratedTopicKeys.insert(topicKey)
    }
    func clearAll() { documents = [:] }
}

@MainActor
struct TopicsViewModelTests {
    private func makeViewModel() async throws -> (TopicsViewModel, StubTopicsGateway) {
        let overview = try decode(
            RemoteTopicsOverview.self, #"{"topics":[\#(summaryJSON())],"private_topics_consented":false}"#
        )
        let gateway = StubTopicsGateway(overview: overview, detail: try decode(RemoteTopicDetail.self, detailJSON()))
        let viewModel = TopicsViewModel(
            gateway: gateway,
            cache: InMemoryTopicsCache(),
            locale: Locale(identifier: "en")
        )
        await viewModel.configure(currentUserID: TopicIDs.me, coupleID: TopicIDs.couple)
        return (viewModel, gateway)
    }

    @Test func aSkipShowsAtOnceAndGoesBackWhenRefused() async throws {
        let (viewModel, gateway) = try await makeViewModel()
        await viewModel.follow("travel_and_places")
        let topicItems = try #require(viewModel.items["travel_and_places"])
        let fresh = try #require(topicItems.first { $0.question.questionID == TopicIDs.freshQuestion })

        await gateway.failSkips(with: URLError(.notConnectedToInternet))
        await viewModel.setSkipped(fresh.question, skipped: true)
        #expect(viewModel.sections(for: "travel_and_places").skipped.isEmpty)
        #expect(viewModel.notice == .skipFailed(.offline))
        #expect(await gateway.skipCalls.first?.0 == TopicIDs.freshQuestion)
    }

    @Test func aPreviousCouplesAnswersStayOutWhenOnlyTheCoupleChanges() async throws {
        let (viewModel, _) = try await makeViewModel()
        let key = "travel_and_places"
        await viewModel.follow(key)
        #expect(viewModel.items[key]?.count == 2)
        await viewModel.configure(currentUserID: TopicIDs.me, coupleID: UUID())
        #expect(viewModel.items[key] == nil)
        await viewModel.refreshTopic(key)
        #expect(viewModel.items[key] == nil)
        await viewModel.configure(currentUserID: TopicIDs.me, coupleID: TopicIDs.couple)
        #expect(viewModel.items[key]?.count == 2)
    }

    @Test func aTopicThatLeavesTheShelfLeavesThePhone() async throws {
        let (viewModel, gateway) = try await makeViewModel()
        await viewModel.follow("travel_and_places")
        #expect(viewModel.items["travel_and_places"] != nil)

        let empty = #"{"topics":[],"private_topics_consented":false}"#
        await gateway.setOverview(try decode(RemoteTopicsOverview.self, empty))
        await viewModel.refreshOverview()
        #expect(viewModel.items["travel_and_places"] == nil)
        // A late read of the removed topic doesn't bring it back.
        await viewModel.follow("travel_and_places")
        #expect(viewModel.items["travel_and_places"] == nil)
    }

    @Test func anAcceptedSkipYieldsToTheServersLaterAnswer() async throws {
        let (viewModel, _) = try await makeViewModel()
        await viewModel.follow("travel_and_places")
        let topicItems = try #require(viewModel.items["travel_and_places"])
        let fresh = try #require(topicItems.first { $0.question.questionID == TopicIDs.freshQuestion })

        // The stub keeps reporting the question as not skipped, as when the partner
        // answered it right after the skip.
        await viewModel.setSkipped(fresh.question, skipped: true)
        #expect(viewModel.pendingSkips.isEmpty)
        #expect(viewModel.sections(for: "travel_and_places").skipped.isEmpty)
    }
}

/// A topic question as the server returns it, with the answers given. Picks of two show as "By the
/// sea" and "In the mountains".
private func roundQuestion(
    _ kinds: [DailyChallengeAnswerKind],
    own: DailyAnswerDetailRow? = nil,
    partner: DailyAnswerDetailRow? = nil,
    canViewPartnerAnswer: Bool = false
) throws -> DailyChallengeQuestion {
    var row = dailyQuestionRow(
        answerKinds: kinds,
        ownAnswerID: own?.answerID,
        ownAnsweredAt: own.map { _ in TestDailyChallengeIDs.answerDate },
        partnerAnswerID: partner?.answerID,
        partnerAnsweredAt: partner.map { _ in TestDailyChallengeIDs.answerDate },
        canViewPartnerAnswer: canViewPartnerAnswer
    )
    row.topicKey = "travel_and_places"
    row.optionAEN = "By the sea"
    row.optionBEN = "In the mountains"
    let questions = DailyChallengeQuestion.list(
        rows: [row], answerDetails: [own, partner].compactMap(\.self), locale: Locale(identifier: "en")
    )
    return try #require(questions.first)
}

private func answer(
    by userID: UUID,
    option: DailyAnswerOption? = nil,
    person: UUID? = nil,
    text: String? = nil
) -> DailyAnswerDetailRow {
    var detail = dailyAnswerDetail(
        answerUserID: userID, answerID: UUID(), isOwnAnswer: userID == TopicIDs.me,
        textBody: text, selectedUserID: person
    )
    detail.selectedOption = option
    return detail
}

struct TopicRoundTests {
    /// The round is open under the App Lock when the partner answers.
    @MainActor
    @Test func answersTurnedOverBehindTheAppLockAreSeenAfterTheUnlock() async throws {
        let lock = AppLockTestFixture(enabled: true)
        let chats = InMemoryThreadChatCache()
        let (round, questionID) = try await answeredRound(lock: lock.model, chats: chats)

        await lock.model.unlock()
        #expect(round.phase.isRevealed)
        #expect(round.revealedQuestionID == nil)
        round.markRevealedSeen()
        try await Task.sleep(for: .milliseconds(50))
        #expect(await chats.seenPartnerAnswers(ownerUserID: TopicIDs.me).isEmpty)

        lock.authenticator.result = .success
        await lock.model.unlock()
        #expect(round.revealedQuestionID == questionID)
        round.markRevealedSeen()
        #expect(await waitUntil { await chats.seenPartnerAnswers(ownerUserID: TopicIDs.me) == [questionID] })
    }

    /// A round whose question both have answered, and the question's id.
    @MainActor
    private func answeredRound(
        lock: AppLockModel, chats: InMemoryThreadChatCache
    ) async throws -> (TopicRoundModel, UUID) {
        let mine = answer(by: TopicIDs.me, text: "Bergen")
        let theirs = answer(by: TopicIDs.partner, text: "Lisbon")
        var row = dailyQuestionRow(
            ownAnswerID: mine.answerID, ownAnsweredAt: mine.answeredAt,
            partnerAnswerID: theirs.answerID, partnerAnsweredAt: theirs.answeredAt, canViewPartnerAnswer: true
        )
        row.topicKey = "travel_and_places"
        let topic = try decode(RemoteTopicSummary.self, summaryJSON())
        let detail = RemoteTopicDetail(topic: topic, questions: [RemoteTopicQuestionRow(
            questionID: row.questionID, questionKey: row.questionKey, questionVersionID: row.questionVersionID,
            sortOrder: 1, promptEN: row.promptEN, shortPromptEN: row.shortPromptEN, promptNB: row.promptNB,
            shortPromptNB: row.shortPromptNB, answerKinds: [.text], isSkipped: false, row: row
        )], answerDetails: [mine, theirs])
        let overview = RemoteTopicsOverview(topics: [topic], privateTopicsConsented: false)
        let topics = TopicsViewModel(
            gateway: StubTopicsGateway(overview: overview, detail: detail), cache: InMemoryTopicsCache()
        )
        await topics.configure(currentUserID: TopicIDs.me, coupleID: TopicIDs.couple)
        await topics.follow("travel_and_places")

        let pending = InMemoryPendingSyncOperationRepository()
        let dailyChallenge = DailyChallengeViewModel(
            service: RecordingDailyChallengeService(snapshots: [makeDailySnapshot(rows: [])]),
            draftStore: InMemoryDailyChallengeDraftStore(), pendingOperationStore: pending,
            chatService: ThreadChatService(
                gateway: UnavailableThreadChatGateway(), cache: chats, pendingOperationStore: pending
            )
        )
        await dailyChallenge.configure(currentUserID: TopicIDs.me)
        let round = TopicRoundModel(
            round: TopicRound(topicKey: "travel_and_places", questionID: row.questionID),
            topics: topics, dailyChallenge: dailyChallenge, lock: lock
        )
        return (round, row.instanceID)
    }

    @Test func aRoundAsksTheQuestionsNobodyStartedInOrderAndNeverOneForTheMicrophoneOrCamera() throws {
        let partnerStarted = try roundQuestion([.eitherOr], partner: answer(by: TopicIDs.partner, option: .first))
        let questions: [DailyChallengeQuestion] = [
            try roundQuestion([.voice]),
            try roundQuestion([.photo]),
            partnerStarted,
            try roundQuestion([.partnerChoice]),
            try roundQuestion([.eitherOr, .text]),
            try roundQuestion([.voice, .text]),
        ]
        let items = questions.enumerated().map { index, question in
            TopicQuestionItem(question: question, sortOrder: index + 1, isSkipped: false)
        }
        // The pick of two after the partner choice is sending from this phone, so it is started.
        let sending = items[4].id
        let sections = TopicSections(items: items, isSending: { $0 == sending })

        let first = try #require(sections.roundQuestion())
        #expect(first.id == items[3].id)
        let second = try #require(sections.roundQuestion(after: first))
        #expect(second.id == items[5].id)
        #expect(sections.roundQuestion(after: second) == nil)

        #expect(TopicRoundComposer(items[0].question) == nil)
        #expect(TopicRoundComposer(items[1].question) == nil)
        #expect(TopicRoundComposer(items[3].question) == .partnerChoice)
        let options = DailyAnswerOptions(first: "By the sea", second: "In the mountains")
        #expect(TopicRoundComposer(items[4].question) == .pick(options))
        #expect(TopicRoundComposer(items[5].question) == .text)
    }

    @Test func theCardsTurnOverOnlyOnceBothAnswersCanBeRead() throws {
        let fresh = try roundQuestion([.eitherOr])
        #expect(TopicRoundPhase(fresh, isSending: false) == .answering)
        #expect(TopicRoundPhase(fresh, isSending: true) == .lockedIn)

        let mine = answer(by: TopicIDs.me, option: .first)
        let theirs = answer(by: TopicIDs.partner, option: .first)
        let partnerFirst = try roundQuestion([.eitherOr], partner: theirs)
        #expect(TopicRoundPhase(partnerFirst, isSending: false) == .answering)
        #expect(TopicRoundPhase(try roundQuestion([.eitherOr], own: mine), isSending: false) == .lockedIn)
        // The server has both but has not opened the partner's to this person yet.
        let notOpened = try roundQuestion([.eitherOr], own: mine, partner: theirs, canViewPartnerAnswer: false)
        #expect(TopicRoundPhase(notOpened, isSending: false) == .lockedIn)
        let both = try roundQuestion([.eitherOr], own: mine, partner: theirs, canViewPartnerAnswer: true)
        #expect(TopicRoundPhase(both, isSending: false) == .revealed(.same))
    }

    @Test func picksMatchOnTheSameOptionOrTheSamePersonAndWordsAreNotCompared() {
        let me = TopicIDs.me
        let partner = TopicIDs.partner
        #expect(TopicRoundMatch(
            own: answer(by: me, option: .first).detail, partner: answer(by: partner, option: .second).detail
        ) == .different)
        // Both picked the partner: "you" on this phone and "me" on theirs.
        #expect(TopicRoundMatch(
            own: answer(by: me, person: partner).detail, partner: answer(by: partner, person: partner).detail
        ) == .same)
        // Each picked themselves.
        #expect(TopicRoundMatch(
            own: answer(by: me, person: me).detail, partner: answer(by: partner, person: partner).detail
        ) == .different)
        #expect(TopicRoundMatch(
            own: answer(by: me, text: "The ferry").detail, partner: answer(by: partner, text: "The ferry").detail
        ) == .none)
    }
}
