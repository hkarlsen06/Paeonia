import Foundation
import Testing
@testable import PaeoniaApp

/// What Search finds of the answers given in topics, through the phone's real caches and archive. Each
/// search is a new opening of Search. Every text here is synthetic.
@MainActor
struct SearchTopicsTests {
    private let owner = UUID()
    private let couple = UUID()
    private let server: TopicServer
    private let topics: TopicsViewModel
    private let cache: FileTopicsCache
    private let archive: HistoryArchive
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SearchTopicsTests-\(UUID().uuidString)", isDirectory: true)

    init() async {
        server = TopicServer(owner: owner, couple: couple)
        cache = FileTopicsCache(directoryURL: directory.appending(path: "topics"))
        archive = HistoryArchive(directoryURL: directory.appending(path: "archive"))
        topics = TopicsViewModel(gateway: server, cache: cache, searchArchive: archive)
        await topics.configure(currentUserID: owner, coupleID: couple)
    }

    @Test func aTopicNeverOpenedOnThisPhoneIsFoundAndStaysFoundOffline() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        await server.set([
            .init("travel", own: "Zephyrmark mine", partner: "Zephyrmark theirs"),
            .init("travel", own: "Zephyrmark waiting", partner: nil),
            .init("travel", own: "Zephyrmark put aside", partner: "Zephyrmark aside", isSkipped: true),
            .init("home", own: nil, partner: "Zephyrmark sealed"),
        ])
        let found = await search("zephyrmark")
        #expect(found.titles == ["Zephyrmark mine", "Zephyrmark theirs", "Zephyrmark waiting"])
        #expect(!found.isPartial)
        // A question without a page opens its topic.
        #expect(found.results.first { $0.title == "Zephyrmark waiting" }?.destination == .topic("travel"))

        await server.goDown()
        let offline = await search("zephyrmark")
        #expect(offline.titles == found.titles)
        #expect(offline.isPartial)
    }

    @Test func anAnswerThisPersonHasNotOpenedIsNotKeptAndIsFoundOnceItIs() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        await server.set([.init("travel", own: "Mine", partner: "Zephyrmark theirs", isOpened: false)])
        #expect(await search("zephyrmark").titles.isEmpty)
        #expect(await archived().answers.map(\.isOwnAnswer) == [true])

        await server.set([.init("travel", own: "Mine", partner: "Zephyrmark theirs")])
        #expect(await search("zephyrmark").titles == ["Zephyrmark theirs"])
    }

    @Test func aDeletedAnswerIsGoneAlsoWhenTheCountsStayTheSame() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        await server.set([.init("travel", own: "Mine", partner: "Zephyrmark first")])
        #expect(await search("zephyrmark").titles == ["Zephyrmark first"])
        await server.set([.init("travel", own: "Mine", partner: "Zephyrmark second")])
        #expect(await search("zephyrmark").titles == ["Zephyrmark second"])
    }

    @Test func aPrivateTopicIsReadKeptAndFoundOnlyWithThisPersonsYes() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let answers: [TopicServer.Answered] = [
            .init("flirt", own: "Zephyrmark flirt", partner: "Theirs"),
            .init("travel", own: "Zephyrmark", partner: "Theirs"),
        ]
        await server.set(answers, consents: false)
        #expect(await search("zephyrmark").titles == ["Zephyrmark"])
        #expect(await server.takeRequests() == ["travel"])

        await server.set(answers, consents: true)
        #expect(await search("zephyrmark").titles == ["Zephyrmark", "Zephyrmark flirt"])
        // Until the server has been asked, Search shows nothing of it.
        #expect(await search("zephyrmark", isChecked: false).titles == ["Zephyrmark"])

        // Taken back on another phone.
        await server.set(answers, consents: false)
        #expect(await search("zephyrmark", readsOlder: false).titles == ["Zephyrmark"])
        #expect(await waitUntil { await archived().topics.isEmpty })
        #expect(await search("zephyrmark").titles == ["Zephyrmark"])
        #expect(await archived().topics.keys.sorted() == ["travel"])
    }

    /// The yes can have been taken back on another phone since, and this one can't know.
    @Test func aSavedYesShowsNothingPrivateUntilTheServerAnswersInThisRunOfTheApp() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        await server.set([
            .init("flirt", own: "Zephyrmark flirt", partner: "Theirs"),
            .init("travel", own: "Zephyrmark", partner: "Theirs"),
        ], consents: true)
        #expect(await search("zephyrmark").titles == ["Zephyrmark", "Zephyrmark flirt"])
        for key in ["flirt", "travel"] {
            await cache.saveDetail(try await server.loadTopic(key: key), ownerUserID: owner)
        }

        await server.goDown()
        #expect(await search("zephyrmark").titles == ["Zephyrmark"])
        // The app is opened again without a connection, and somebody opens Flirt.
        let reopened = TopicsViewModel(
            gateway: server, cache: FileTopicsCache(directoryURL: directory.appending(path: "topics")),
            searchArchive: archive
        )
        await reopened.configure(currentUserID: owner, coupleID: couple)
        reopened.open("flirt")
        #expect(await waitUntil { reopened.failedTopics["flirt"] != nil })
        #expect(reopened.items["flirt"] == nil)
        #expect(reopened.items["travel"]?.count == 1)
        #expect(!reopened.needsPrivateTopicsConsent(toOpen: "flirt"))

        await server.comeBack()
        await reopened.refreshOverview()
        #expect(await waitUntil { reopened.items["flirt"]?.count == 1 })
        #expect(reopened.failedTopics["flirt"] == nil)
        #expect(await search("zephyrmark").titles == ["Zephyrmark", "Zephyrmark flirt"])
    }

    /// The server deletes what a partner wrote in Flirt when they take their yes back. This phone has an old copy.
    @Test func aPartnersOldPrivateAnswersStayOutUntilTheTopicIsReadAgain() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        await server.set([.init("flirt", own: "Mine", partner: "Zephyrmark theirs")], consents: true)
        await topics.refreshOverview()
        await cache.saveDetail(try await server.loadTopic(key: "flirt"), ownerUserID: owner)

        await server.set([.init("flirt", own: "Mine", partner: nil)], consents: true)
        await server.fail("flirt")
        // The app is opened again. The server answers, and the topic itself can't be read yet.
        let reopenedCache = FileTopicsCache(directoryURL: directory.appending(path: "topics"))
        let reopened = TopicsViewModel(gateway: server, cache: reopenedCache, searchArchive: archive)
        await reopened.configure(currentUserID: owner, coupleID: couple)
        #expect(reopened.hasCheckedPrivateTopics)
        #expect(reopened.items["flirt"] == nil)
        #expect(await reopenedCache.document(ownerUserID: owner).details["flirt"] != nil)
        let content = await loader(reopenedCache).load(
            ownerUserID: owner, coupleID: couple, memories: [], stories: [], topics: .answered
        )
        #expect(content.questions.isEmpty)
    }

    @Test func aNewOverviewWithConsentWithdrawnCannotReopenCachedPrivateAnswers() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let answers: [TopicServer.Answered] = [.init("flirt", own: "Mine", partner: "Theirs")]
        await server.set(answers, consents: true)
        await cache.saveDetail(try await server.loadTopic(key: "flirt"), ownerUserID: owner)
        // The live feed replaces the overview first, leaving the old answers in the same document.
        await server.set(answers, consents: false)
        await cache.saveOverview(try await server.loadOverview(), ownerUserID: owner)
        let reopened = TopicsViewModel(gateway: server, cache: cache, searchArchive: archive)
        await reopened.configure(currentUserID: owner, coupleID: couple)
        #expect(reopened.items["flirt"] == nil)
        await reopened.refreshTopic("flirt")
        #expect(reopened.items["flirt"] == nil)
        #expect(await waitUntil { await cache.document(ownerUserID: owner).details["flirt"] == nil })
    }

    @Test func aTopicThatCouldNotBeReadSaysSoAndKeepsWhatWasThere() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        await server.set([.init("travel", own: "Zephyrmark", partner: "Theirs")])
        _ = await search("zephyrmark")
        await server.set([
            .init("travel", own: "Zephyrmark", partner: "Theirs"),
            .init("home", own: "Zephyrmark home", partner: "Theirs"),
        ])
        await server.fail("travel")
        await server.fail("home")
        let found = await search("zephyrmark")
        #expect(found.titles == ["Zephyrmark"])
        #expect(found.isPartial)
    }

    /// Search opens an old copy of a topic's screen and a newer read of its own, and the other way around.
    @Test func theCopyReadLastWins() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        await server.set([.init("travel", own: "Zephyrmark one", partner: "Theirs")])
        await topics.refreshOverview()
        await cache.saveDetail(try await server.loadTopic(key: "travel"), ownerUserID: owner)
        await server.set([.init("travel", own: "Zephyrmark two", partner: "Theirs")])
        #expect(await search("zephyrmark").titles == ["Zephyrmark two"])

        await server.set([.init("travel", own: "Zephyrmark three", partner: "Theirs")])
        await cache.saveDetail(try await server.loadTopic(key: "travel"), ownerUserID: owner)
        await server.goDown()
        #expect(await search("zephyrmark").titles == ["Zephyrmark three"])
    }

    @Test func aDailyAnswerThisPersonHasNotOpenedIsNotKeptAndIsFoundOnceItIs() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        for isOpened in [false, true] {
            await server.setDaily([
                .init("daily", own: "Zephyrmark mine", partner: "Zephyrmark theirs", isOpened: isOpened),
            ])
            let titles: Set<String> = isOpened ? ["Zephyrmark mine", "Zephyrmark theirs"] : ["Zephyrmark mine"]
            #expect(await search("zephyrmark").titles == titles)
            #expect(await archived().answers.count == titles.count)
        }
    }

    // MARK: - Fixtures

    private struct Found {
        let results: [SearchResult]
        let isPartial: Bool
        var titles: Set<String> { Set(results.filter { $0.kind == .answer }.compactMap(\.title)) }
    }

    private struct Kept {
        let topics: [String: ArchivedTopic]
        let answers: [DailyAnswerDetailRow]
    }

    private var archiveOwner: HistoryArchive.Owner { .init(userID: owner, coupleID: couple) }

    private func archived() async -> Kept {
        let rest = await archive.rest(of: archiveOwner)
        return Kept(topics: rest.topics, answers: rest.answers + rest.topics.values.flatMap(\.answers))
    }

    /// Opens Search the way `MainTabView` does.
    private func search(_ text: String, isChecked: Bool = true, readsOlder: Bool = true) async -> Found {
        var check = TopicsCheck.pending
        var older = await OlderHistoryReader.archived(
            from: await loader.olderHistoryStart(ownerUserID: owner, coupleID: couple), in: archive
        )
        if isChecked {
            check = await topics.checkOverviewForSearch() ? .answered : .failed
            if topics.hasPrivateTopicsConsent { await archive.expectPrivateTopics(of: archiveOwner) }
        }
        if isChecked, readsOlder {
            let server = server
            let reader = OlderHistoryReader(
                chats: ChatTestGateway(threadID: UUID(), messageID: UUID()), daily: await server.daily(),
                mail: NoLetters(), storyChain: ScriptedStoryChainDataGateway(),
                topic: { try await server.loadTopic(key: $0) }, readAgain: { _ in }, archive: archive
            )
            let start = await loader.olderHistoryStart(ownerUserID: owner, coupleID: couple, topics: check)
            let purges = await archive.purgeCount()
            for await history in reader.read(from: start, unlessPurgedSince: purges) { older = history }
        }
        let content = await loader.load(
            ownerUserID: owner, coupleID: couple, names: SearchNames(), memories: [], stories: [],
            older: older, topics: check, locale: Locale(identifier: "en")
        )
        return Found(
            results: SearchLibrary(content).search(SearchQuery(text)).all, isPartial: content.historyIsPartial
        )
    }

    private var loader: SearchLocalContentLoader { loader(cache) }

    private func loader(_ cache: FileTopicsCache) -> SearchLocalContentLoader {
        SearchLocalContentLoader(
            chatService: ThreadChatService(
                gateway: ChatTestGateway(threadID: UUID(), messageID: UUID()), cache: InMemoryThreadChatCache(),
                pendingOperationStore: InMemoryPendingSyncOperationRepository()
            ),
            snapshotCache: InMemoryDailyChallengeSnapshotCache(), topicsCache: cache,
            storyChainCache: FileStoryChainCache.inMemory()
        )
    }
}

/// Stands in for the topics and the history of daily questions on the server.
private actor TopicServer: TopicsGateway {
    struct Answered {
        let topic: String
        let own: String?
        let partner: String?
        var isOpened = true
        var isSkipped = false

        init(_ topic: String, own: String?, partner: String?, isOpened: Bool = true, isSkipped: Bool = false) {
            self.topic = topic
            self.own = own
            self.partner = partner
            self.isOpened = isOpened
            self.isSkipped = isSkipped
        }
    }

    private let owner: UUID
    private let couple: UUID
    private var answered: [Answered] = []
    private var dailyAnswered: [Answered] = []
    private var consents = false
    private var isDown = false
    private var failing: Set<String> = []
    private var requests: Set<String> = []

    init(owner: UUID, couple: UUID) {
        self.owner = owner
        self.couple = couple
    }

    func set(_ answered: [Answered], consents: Bool = false) {
        self.answered = answered
        self.consents = consents
    }

    func setDaily(_ answered: [Answered]) { dailyAnswered = answered }
    func goDown() { isDown = true }
    func comeBack() { isDown = false }
    func fail(_ topic: String) { failing.insert(topic) }

    func takeRequests() -> Set<String> {
        defer { requests = [] }
        return requests
    }

    func daily() -> RecordingDailyChallengeReadGateway {
        let rounds = dailyAnswered.enumerated().map { round($1, number: 100 + $0) }
        return RecordingDailyChallengeReadGateway(
            rows: [], historyRows: rounds.map(\.row), historyDetails: rounds.flatMap(\.answers)
        )
    }

    func loadOverview() throws -> RemoteTopicsOverview {
        guard !isDown else { throw URLError(.notConnectedToInternet) }
        return RemoteTopicsOverview(
            topics: Set(answered.map(\.topic)).sorted().map(summary), privateTopicsConsented: consents
        )
    }

    func loadTopic(key: String) throws -> RemoteTopicDetail {
        guard !isDown, !failing.contains(key) else { throw URLError(.notConnectedToInternet) }
        requests.insert(key)
        let rounds = answered.enumerated().filter { $1.topic == key }.map { ($1, round($1, number: $0)) }
        return RemoteTopicDetail(
            topic: summary(key),
            questions: rounds.map { given, round in
                RemoteTopicQuestionRow(
                    questionID: round.row.questionID, questionKey: "synthetic", questionVersionID: UUID(), sortOrder: 0,
                    promptEN: "", shortPromptEN: "", promptNB: "", shortPromptNB: "", answerKinds: [.text],
                    isSkipped: given.isSkipped, row: round.row
                )
            },
            answerDetails: rounds.flatMap(\.1.answers)
        )
    }

    private func summary(_ key: String) -> RemoteTopicSummary {
        let given = answered.filter { $0.topic == key && !$0.isSkipped }
        return RemoteTopicSummary(
            topicKey: key, collectionID: UUID(), sortOrder: 0, isPrivate: key == "flirt", titleEN: key, subtitleEN: "",
            titleNB: key, subtitleNB: "", totalCount: given.count,
            togetherCount: given.count { $0.own != nil && $0.partner != nil },
            forYouCount: given.count { $0.partner != nil && ($0.own == nil || !$0.isOpened) },
            waitingForPartnerCount: given.count { $0.own != nil && $0.partner == nil }
        )
    }

    /// The reveal rule of the server: a partner's answer comes once the viewer has answered too, whether
    /// or not they have opened it.
    private func round(_ given: Answered, number: Int) -> (row: DailyQuestionRow, answers: [DailyAnswerDetailRow]) {
        let id = { (kind: Int) in
            UUID(uuidString: String(format: "00000000-0000-4000-8000-%06d%06d", kind, number)) ?? UUID()
        }
        let date = Date(timeIntervalSince1970: 1_000)
        var row = DailyQuestionRow(
            coupleDayID: id(1), coupleID: couple, localDate: "2026-11-02", effectiveLocalDate: nil, startsAt: date,
            endsAt: date, instanceID: id(2), instanceStatus: "active", questionID: id(3), questionVersionID: id(4),
            questionKey: "synthetic", promptEN: "A question", shortPromptEN: "", promptNB: "Et spørsmål",
            shortPromptNB: "", answerKinds: [.text], ownAnswerID: given.own.map { _ in id(5) }, ownAnsweredAt: date,
            partnerAnswerID: given.partner.map { _ in id(6) }, partnerAnsweredAt: date,
            canViewPartnerAnswer: given.own != nil, isCurrentDay: false
        )
        row.partnerAnswerSeenAt = given.isOpened && given.own != nil && given.partner != nil ? date : nil
        let answer = { (text: String, isOwn: Bool) in
            let canView = isOwn || given.own != nil
            return DailyAnswerDetailRow(
                coupleDayID: id(1), instanceID: id(2), answerUserID: isOwn ? self.owner : id(7),
                answerID: id(isOwn ? 5 : 6), answeredAt: date, isOwnAnswer: isOwn, canViewAnswer: canView,
                textBody: canView ? text : nil, selectedUserID: nil, mediaAssetIDs: []
            )
        }
        return (row, [given.own.map { answer($0, true) }, given.partner.map { answer($0, false) }].compactMap(\.self))
    }

    func setSkipped(questionID _: UUID, skipped _: Bool) {}
    func setPrivateTopicsConsent(_ consents: Bool, notice _: String) { self.consents = consents }
    nonisolated func topicUpdates(key _: String) -> AsyncStream<RemoteTopicDetail> { AsyncStream { $0.finish() } }
}

private struct NoLetters: TestMailGateway {}
