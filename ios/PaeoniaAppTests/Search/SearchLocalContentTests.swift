import Foundation
import Testing
@testable import PaeoniaApp

/// Search reads the phone's real caches through `SearchLocalContentLoader` and applies the
/// screens' rules on the phone. Every text here is synthetic.
@MainActor
struct SearchLocalContentTests {
    private let owner = UUID()
    private let partner = UUID()
    private let couple = UUID()
    private let questionID = UUID()
    private let threadID = UUID()
    private let chatCache = InMemoryThreadChatCache()
    private let snapshotCache = InMemoryDailyChallengeSnapshotCache()
    private let storyChainCache = FileStoryChainCache.inMemory()
    private let topicsDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SearchLocalContentTests-\(UUID().uuidString)", isDirectory: true)

    @Test func findsAnswersAndChatsOnlyWhereTheQuestionsPageWouldShowThem() async {
        let shared = round(own: UUID(), partner: UUID())
        await saveRounds(
            [shared.row],
            answers: [
                answer(shared, isOwn: true, body: "Zephyrmark own words"),
                answer(shared, isOwn: false, body: "Zephyrmark partner words"),
            ]
        )
        let message = await saveChat(body: "Zephyrmark in the chat")

        let content = await load()
        let results = search("zephyrmark", in: content)

        #expect(Set(results.filter { $0.kind == .answer }.compactMap(\.title))
            == ["Zephyrmark own words", "Zephyrmark partner words"])
        #expect(results.first { $0.kind == .message }?.destination == .message(.question(questionID), message.id))
        #expect(search("quillon", in: content).map(\.kind) == [.question])
    }

    @Test func aPartnersHiddenAnswerAndAnUnsharedQuestionNeverMatch() async {
        // The partner answered, this person did not, so the server let the phone keep only that
        // the answer exists. Nobody can open the question's page yet.
        let unshared = round(own: nil, partner: UUID())
        await saveRounds([unshared.row], answers: [answer(unshared, isOwn: false, body: "Zephyrmark", canView: false)])
        await saveChat(body: "Zephyrmark before both answered")

        let results = search("zephyrmark", in: await load())
        #expect(results.isEmpty)
        #expect(search("quillon", in: await load()).isEmpty)
    }

    /// Opening the question's page opens the answer and shows the chat under it.
    @Test func aPartnersAnswerAndWhatTheyWroteAboutItWaitUntilThisPersonOpensIt() async {
        let unopened = round(own: UUID(), partner: UUID(), isOpened: false)
        let answers = [
            answer(unopened, isOwn: true, body: "Zephyrmark own words"),
            answer(unopened, isOwn: false, body: "Zephyrmark partner words"),
        ]
        await saveRounds([unopened.row], answers: answers)
        await saveChat(body: "Zephyrmark about my answer")
        #expect(search("zephyrmark", in: await load()).map(\.title) == ["Zephyrmark own words"])

        // Opened on this phone, before the server knows.
        _ = await chatCache.markPartnerAnswerSeen(ownerUserID: owner, instanceID: unopened.row.instanceID)
        #expect(search("zephyrmark", in: await load()).count == 3)
    }

    @Test func aReplyBetweenTheTwoHistoryReadsWaitsForItsReveal() {
        // An earlier round already made the question searchable.
        let shared = round(own: UUID(), partner: UUID())
        let waiting = round(own: UUID(), partner: nil)
        let rounds = [shared.row, waiting.row]
        let reply = answer(waiting, isOwn: false, body: "Zephyrmark reply")
        #expect([reply].opened(in: rounds, seen: []).isEmpty)
        let question = SearchQuestion(questionID: questionID, rounds: rounds, answers: [reply])
        #expect(search("zephyrmark", in: SearchLocalContent(questions: [question])).isEmpty)
    }

    @Test func aTakenBackMessageAndAChatOfADeletedStoryNoLongerMatch() async {
        let shared = round(own: UUID(), partner: UUID())
        await saveRounds([shared.row], answers: [])
        let message = await saveChat(body: "Zephyrmark taken back")
        await chatCache.markDeleted(ownerUserID: owner, subjectID: questionID, messageID: message.id, at: .now)

        let storyID = UUID()
        let storyThread = UUID()
        let reply = chatMessage(subjectID: storyID, threadID: storyThread, body: "Zephyrmark on a story")
        let storySummary = summary(.story(storyID), thread: storyThread, last: reply)
        let kept = await chatCache.summaries(ownerUserID: owner)
        await chatCache.saveSummaries(kept + [storySummary], ownerUserID: owner)
        await chatCache.saveMessages([reply], ownerUserID: owner, subjectID: storyID)

        // The story is gone from the phone, so its replies are too.
        #expect(search("zephyrmark", in: await load()).isEmpty)

        let story = Story(id: storyID, authorUserID: partner, mediaAssetID: UUID(), caption: "Lake", createdAt: .now)
        let found = search("zephyrmark", in: await load(stories: [story]))
        #expect(found.map(\.destination) == [.message(.story(storyID), reply.id)])
    }

    @Test func aDeletionReadBySearchWinsOverTheLastChatPageAndItsPreview() async {
        defer { try? FileManager.default.removeItem(at: topicsDirectory) }
        await saveRounds([round(own: UUID(), partner: UUID()).row], answers: [])
        let message = await saveChat(body: "Zephyrmark taken back")
        let gone = ThreadChatNamedMessage(
            name: .init(id: message.id, digest: "deleted"), createdAt: message.createdAt, message: message.takenBack
        )
        var chat = ArchivedChat(threadID: threadID)
        _ = chat.replace(before: nil, with: .init(names: [gone.name], messages: [gone], hasMore: false), missing: [])
        let archive = HistoryArchive(directoryURL: topicsDirectory.appending(path: "archive"))
        let person = HistoryArchive.Owner(userID: owner, coupleID: couple)
        await archive.save(chat, of: person, unlessPurgedSince: 0)
        var start = OlderHistoryStart(owner: person)
        start.knowsChats = true
        start.otherChats = [.init(threadID: threadID, subject: .question(questionID), updatedAt: .now)]
        let older = await OlderHistoryReader.archived(from: start, in: archive)
        #expect(search("zephyrmark", in: await load()).count == 1)
        #expect(search("zephyrmark", in: await load(older: older)).isEmpty)
    }

    @Test func anotherCouplesCopiesAreNotSearched() async {
        let shared = round(own: UUID(), partner: UUID(), couple: UUID())
        await saveRounds([shared.row], answers: [answer(shared, isOwn: true, body: "Zephyrmark")])
        let earlier = chatMessage(subjectID: questionID, threadID: threadID, body: "Zephyrmark")
        await chatCache.saveSummaries(
            [summary(.question(questionID), thread: threadID, last: earlier, couple: UUID())],
            ownerUserID: owner
        )
        await chatCache.saveMessages([earlier], ownerUserID: owner, subjectID: questionID)
        let memories = [couple, UUID()].map { id in
            let row = MemoryRemoteRow.fixture(
                ownerUserID: owner, memoryID: UUID(), coupleID: id, title: "Zephyrmark", syncUpdatedAt: .now
            )
            return MemoryRecord(snapshot: row.snapshot(ownerUserID: owner))
        }
        let results = search("zephyrmark", in: await load(memories: memories))
        #expect(results.map(\.destination) == [.memory(memories[0].snapshot.memoryID)])
    }

    @Test func aChatWhoseOlderMessagesAreNotOnThePhoneMakesTheHistoryPartial() async {
        snapshotCache.save(emptySnapshot(), ownerUserID: owner)
        await storyChainCache.saveState(storyChainState(currentStory: nil), ownerUserID: owner)
        await FileTopicsCache(directoryURL: topicsDirectory)
            .saveOverview(RemoteTopicsOverview(topics: [], privateTopicsConsented: false), ownerUserID: owner)
        #expect(await load().historyIsPartial == false)

        // A summary names its newest message, but none of the chat was read on this phone.
        let shared = round(own: UUID(), partner: UUID())
        await saveRounds([shared.row], answers: [])
        let newest = chatMessage(subjectID: questionID, threadID: threadID, body: "Zephyrmark newest")
        let newestSummary = summary(.question(questionID), thread: threadID, last: newest)
        await chatCache.saveSummaries([newestSummary], ownerUserID: owner)

        let content = await load()
        #expect(content.historyIsPartial)
        // The newest message is still found from the summary.
        #expect(search("zephyrmark", in: content).map(\.kind) == [.message])
    }

    @Test func finishedStoryChainLinesAreFound() async {
        let story = RemoteStoryChainStory(
            id: UUID(), storyNumber: 1, starterUserID: owner, openingID: nil, openingText: "Once",
            state: .finished,
            lines: [RemoteStoryLine(id: UUID(), number: 1, authorUserID: partner, text: "a zephyrmark sang",
                                    dareWord: nil, createdAt: .now)],
            title: "Night", seenByMe: true, createdAt: .now, updatedAt: .now
        )
        // A fresh install can search older history before the game has loaded on this phone.
        let archive = HistoryArchive(directoryURL: topicsDirectory.appending(path: "archive"))
        defer { try? FileManager.default.removeItem(at: topicsDirectory) }
        let person = HistoryArchive.Owner(userID: owner, coupleID: couple)
        await archive.save(HistoryArchive.Rest(wholeStories: [story]), of: person, unlessPurgedSince: 0)
        let older = await OlderHistoryReader.archived(from: OlderHistoryStart(owner: person), in: archive)
        #expect(search("zephyrmark", in: await load(older: older)).map(\.destination) == [.storyChain(story.id)])

        await storyChainCache.saveState(storyChainState(currentStory: story), ownerUserID: owner)

        let results = search("zephyrmark", in: await load())
        #expect(results.map(\.destination) == [.storyChain(story.id)])
        #expect(results.first?.title == "Night")
    }

    @Test func olderHistoryIsFoundOnlyWithinTheSameCouple() async {
        let shared = round(own: UUID(), partner: UUID())
        await saveRounds([shared.row], answers: [])
        let newest = await saveChat(body: "Good night")
        let earlier = chatMessage(subjectID: questionID, threadID: threadID, body: "Zephyrmark long ago")

        let older = OlderHistory(coupleID: couple, messages: [questionID: [earlier]])
        #expect(search("zephyrmark", in: await load(older: older)).map(\.key) == [earlier.id])
        #expect(search("night", in: await load(older: older)).map(\.key) == [newest.id])
        let formerCouples = OlderHistory(coupleID: UUID(), messages: [questionID: [earlier]])
        #expect(search("zephyrmark", in: await load(older: formerCouples)).isEmpty)
    }

    /// "Flat" is both a home and a shape.
    @Test(arguments: [
        ("apartment", "Visning av en leilighet"), ("flat", "Visning av en leilighet"), ("flat", "Helt flatt landskap"),
    ])
    func theWordTableInTheAppFindsAMeaningInTheOtherLanguage(search: String, caption: String) {
        let story = story(caption)
        #expect(self.search(search, in: SearchLocalContent(stories: [story])).map(\.destination) == [.story(story.id)])
    }

    @Test func aPhotoNobodyWroteAboutIsFoundByWhatIsInIt() {
        let photo = story(nil)
        var content = SearchLocalContent(stories: [photo, story("Good night")])
        #expect(search("bursdagskake", in: content).isEmpty)
        content.photos = [photo.mediaAssetID: PhotoContents(things: ["birthday_cake"], text: "Pizzeria Napoli")]
        #expect(search("bursdagskake", in: content).map(\.destination) == [.story(photo.id)])
        #expect(search("pizzeria", in: content).map(\.destination) == [.story(photo.id)])
    }

    // MARK: - Fixtures

    private func story(_ caption: String?) -> Story {
        Story(id: UUID(), authorUserID: partner, mediaAssetID: UUID(), caption: caption, createdAt: .now)
    }

    private func search(_ text: String, in content: SearchLocalContent) -> [SearchResult] {
        SearchLibrary(content).search(SearchQuery(text)).all
    }

    private func load(
        stories: [Story] = [], memories: [MemoryRecord] = [], older: OlderHistory = .none
    ) async -> SearchLocalContent {
        let service = ThreadChatService(
            gateway: ChatTestGateway(threadID: threadID, messageID: UUID()),
            cache: chatCache,
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        let loader = SearchLocalContentLoader(
            chatService: service,
            snapshotCache: snapshotCache,
            topicsCache: FileTopicsCache(directoryURL: topicsDirectory),
            storyChainCache: storyChainCache
        )
        return await loader.load(
            ownerUserID: owner, coupleID: couple, names: SearchNames(), memories: memories, stories: stories,
            older: older, locale: Locale(identifier: "en")
        )
    }

    private struct Round {
        let row: DailyQuestionRow
    }

    private func round(
        own: UUID?, partner partnerAnswer: UUID?, isOpened: Bool = true, couple roundCouple: UUID? = nil
    ) -> Round {
        var row = DailyQuestionRow(
            coupleDayID: UUID(), coupleID: roundCouple ?? couple, localDate: "2026-11-02", effectiveLocalDate: nil,
            startsAt: Date(timeIntervalSince1970: 1_000), endsAt: Date(timeIntervalSince1970: 90_000),
            instanceID: UUID(), instanceStatus: "active", questionID: questionID, questionVersionID: UUID(),
            questionKey: "synthetic", promptEN: "Where would a quillon take us?", shortPromptEN: "A quillon",
            promptNB: "Hvor tar en quillon oss?", shortPromptNB: "En quillon", answerKinds: [.text],
            ownAnswerID: own, ownAnsweredAt: own.map { _ in .now },
            partnerAnswerID: partnerAnswer, partnerAnsweredAt: partnerAnswer.map { _ in .now },
            canViewPartnerAnswer: own != nil, isCurrentDay: false
        )
        row.partnerAnswerSeenAt = isOpened && own != nil && partnerAnswer != nil ? .now : nil
        return Round(row: row)
    }

    private func answer(_ round: Round, isOwn: Bool, body: String, canView: Bool = true) -> DailyAnswerDetailRow {
        DailyAnswerDetailRow(
            coupleDayID: round.row.coupleDayID, instanceID: round.row.instanceID,
            answerUserID: isOwn ? owner : partner,
            answerID: (isOwn ? round.row.ownAnswerID : round.row.partnerAnswerID) ?? UUID(),
            answeredAt: .now, isOwnAnswer: isOwn, canViewAnswer: canView,
            textBody: canView ? body : nil, selectedUserID: nil, mediaAssetIDs: []
        )
    }

    private func saveRounds(_ rows: [DailyQuestionRow], answers: [DailyAnswerDetailRow]) async {
        let rounds = DailyQuestionChatRoundsRow(
            threadID: threadID, questions: rows, answerDetails: answers, reactions: []
        )
        let generation = await chatCache.purgeGeneration()
        _ = await chatCache.saveLiveRounds(
            rounds, ownerUserID: owner, subjectID: questionID, unlessPurgedSince: generation
        )
    }

    @discardableResult
    private func saveChat(body: String) async -> ThreadChatMessage {
        let message = chatMessage(subjectID: questionID, threadID: threadID, body: body)
        let chatSummary = summary(.question(questionID), thread: threadID, last: message)
        await chatCache.saveSummaries([chatSummary], ownerUserID: owner)
        await chatCache.saveMessages([message], ownerUserID: owner, subjectID: questionID)
        return message
    }

    private func chatMessage(subjectID: UUID, threadID: UUID, body: String) -> ThreadChatMessage {
        ThreadChatMessage(
            id: UUID(), threadID: threadID, subjectID: subjectID, senderUserID: partner, body: body,
            createdAt: .now, clientOperationID: nil, delivery: .sent
        )
    }

    private func summary(
        _ subject: ThreadChatSubject,
        thread: UUID,
        last: ThreadChatMessage,
        couple summaryCouple: UUID? = nil
    ) -> ThreadChatSummary {
        ThreadChatSummary(
            threadID: thread, coupleID: summaryCouple ?? couple, subject: subject,
            createdAt: last.createdAt, updatedAt: last.createdAt,
            lastMessageID: last.id, lastMessageAt: last.createdAt,
            lastMessageSenderUserID: last.senderUserID, lastMessageBody: last.body
        )
    }

    private func storyChainState(currentStory: RemoteStoryChainStory?) -> RemoteStoryChainState {
        RemoteStoryChainState(
            userID: owner, partnerUserID: partner, coupleID: couple, dataEpoch: "1", game: nil,
            currentStory: currentStory, openingChoices: nil, wordChoices: nil
        )
    }

    private func emptySnapshot() -> DailyChallengeRemoteSnapshotRow {
        DailyChallengeRemoteSnapshotRow(questions: [], answerDetails: [], streak: nil, generatedAt: .now)
    }
}

extension SearchLocalContentTests {
    @Test func justUsHidesMessagesForAnotherThreadWithoutDeletingThem() async {
        let subject = ThreadChatSubject.couple
        let old = UUID()
        func failed(_ thread: UUID?, in couple: UUID? = nil) -> ThreadChatMessage {
            ThreadChatMessage(
                id: UUID(), threadID: thread, subjectID: subject.id, senderUserID: owner,
                body: "Try again", createdAt: .now, clientOperationID: UUID(), delivery: .failed, coupleID: couple
            )
        }
        let previous = chatMessage(subjectID: subject.id, threadID: old, body: "Zephyrmark last year")
        let current = chatMessage(subjectID: subject.id, threadID: threadID, body: "Zephyrmark today")
        let retry = failed(nil, in: couple)
        let saved = [previous, failed(old), current, retry, failed(nil, in: UUID())]
        await chatCache.saveMessages(saved, ownerUserID: owner, subjectID: subject.id)
        await chatCache.saveSummaries([summary(subject, thread: threadID, last: current)], ownerUserID: owner)

        let service = ThreadChatService(
            gateway: ChatTestGateway(threadID: threadID, messageID: UUID()), cache: chatCache,
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        let people = DailyChallengeParticipants(
            currentUserID: owner, currentDisplayName: "Me", partnerUserID: partner, partnerDisplayName: "Kim"
        )
        let chat = ThreadChatViewModel(subject: subject, coupleID: couple, participants: people, service: service)
        await chat.readStore(ownerUserID: owner)
        let pair = SiriCouple(ownerUserID: owner, coupleID: couple, partnerUserID: partner, partnerName: "Kim")
        let siri = await SiriChats.snapshot(for: pair, preloadedMemories: [], service: service)

        #expect(Set(chat.messages.map(\.id)) == [current.id, retry.id])
        #expect(Set(siri.messages.map(\.id)) == [current.id, retry.id])
        #expect(search("zephyrmark", in: await load()).map(\.key) == [current.id])
        #expect(await chatCache.messages(ownerUserID: owner, subjectID: subject.id).count == saved.count)
    }
}
