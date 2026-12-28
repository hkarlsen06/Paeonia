import Foundation
import Observation

/// The topics: the card on the Questions tab, the shelf, and each topic's screen.
/// Reads the phone's copy first (`TopicsCaching`), follows the overview through
/// `TopicsLiveFeed` and the open topic through its own subscription. Answering a
/// topic question goes through `DailyChallengeViewModel`, which this hands the
/// topic's questions to, so drafts, sending, the reveal and the chat are shared.
@Observable
final class TopicsViewModel {
    enum Notice: Equatable {
        case loadFailed(PaeoniaFailure)
        case skipFailed(PaeoniaFailure)
    }

    /// Names the question and privacy policy version a person says yes to before
    /// answering private topics. Change it when either changes in a way that needs a
    /// new yes.
    static let privateTopicsNoticeVersion = "2026-11-18"

    private let gateway: (any TopicsGateway)?
    private let cache: any TopicsCaching
    private let searchArchive: HistoryArchive
    private let locale: Locale
    @ObservationIgnored private weak var dailyChallenge: DailyChallengeViewModel?

    private(set) var currentUserID: UUID?
    private(set) var coupleID: UUID?
    private(set) var overview: [TopicSummary] = []
    /// The overview has been read once, from the phone or the server.
    private(set) var hasLoadedOverview = false
    private(set) var overviewFailure: PaeoniaFailure?
    /// This person said yes to answering private topics (Flirt). The server keeps the
    /// yes and refuses an answer there without it, so it is the same on every phone.
    private(set) var hasPrivateTopicsConsent = false
    /// The server has said in this run of the app whether that yes still stands. Until then nothing from a
    /// private topic shows, and the phone keeps its copy (`TopicsCacheDocument.showsPrivateTopic`).
    private(set) var hasCheckedPrivateTopics = false
    /// A yes, or taking it back, is on its way to the server.
    private(set) var isSavingPrivateTopicsConsent = false
    /// Each opened topic's questions, by topic key.
    private(set) var items: [String: [TopicQuestionItem]] = [:]
    /// Topics whose first read failed with nothing on the phone to show, and why.
    private(set) var failedTopics: [String: PaeoniaFailure] = [:]
    /// Skips sent but not yet in a server read, by question id. They show at once.
    private(set) var pendingSkips: [UUID: Bool] = [:]
    /// Questions this phone has shown in each topic. More questions later count as new.
    private(set) var seenQuestionIDs: [String: Set<UUID>] = [:]
    private(set) var celebratedTopicKeys: Set<String> = []
    /// The finished moment to show over a topic's screen, by topic key.
    var celebratingTopicKey: String?
    var notice: Notice?

    @ObservationIgnored private var observeTask: Task<Void, Never>?
    // ponytail: every opened topic stays followed until sign-out or the topic closes.
    // At six topics that is cheap. Stop idle ones if topics grow into the dozens.
    /// The live subscription of each topic opened since sign-in, by key. The view model
    /// owns them, not the topic screen, so the answer cover and a question's page keep
    /// getting the partner's answers while they cover the screen.
    @ObservationIgnored private var followTasks: [String: Task<Void, Never>] = [:]
    /// Skips the server accepted. The next read of their topic decides, whatever it says.
    @ObservationIgnored private var acknowledgedSkips: Set<UUID> = []
    @ObservationIgnored private var details: [String: RemoteTopicDetail] = [:]
    @ObservationIgnored private var remoteOverview: RemoteTopicsOverview?

    init(
        gateway: (any TopicsGateway)? = LiveTopicsGateway.live(),
        cache: any TopicsCaching = FileTopicsCache.shared,
        searchArchive: HistoryArchive = .shared,
        locale: Locale = .current
    ) {
        self.gateway = gateway
        self.cache = cache
        self.searchArchive = searchArchive
        self.locale = locale
    }

    /// Ties answering to the daily challenge, which owns drafts and the send queue.
    func attach(dailyChallenge: DailyChallengeViewModel) {
        self.dailyChallenge = dailyChallenge
        dailyChallenge.onTopicAnswerSynced = { [weak self] topicKey in
            await self?.refreshTopic(topicKey)
        }
    }

    /// One-shot refresh of a single topic after an answer finishes sending over HTTP,
    /// so the reveal lands even while the live WebSocket is still reconnecting.
    func refreshTopic(_ key: String) async {
        guard let gateway, let currentUserID else { return }
        guard let detail = try? await gateway.loadTopic(key: key),
              self.currentUserID == currentUserID
        else { return }
        await receive(detail, ownerUserID: currentUserID)
    }

    /// Loads the phone's copy for this person, then follows changes. A change of the
    /// signed-in user starts over. The couple id may arrive after launch and only
    /// rebuilds the questions.
    func configure(currentUserID: UUID?, coupleID: UUID?) async {
        let userChanged = self.currentUserID != currentUserID
        self.coupleID = coupleID
        guard userChanged else {
            rebuildAllItems()
            return
        }
        self.currentUserID = currentUserID
        overview = []
        hasLoadedOverview = false
        overviewFailure = nil
        hasPrivateTopicsConsent = false
        hasCheckedPrivateTopics = false
        isSavingPrivateTopicsConsent = false
        remoteOverview = nil
        items = [:]
        failedTopics = [:]
        pendingSkips = [:]
        seenQuestionIDs = [:]
        celebratedTopicKeys = []
        celebratingTopicKey = nil
        observeTask?.cancel()
        followTasks.values.forEach { $0.cancel() }
        followTasks = [:]
        acknowledgedSkips = []
        details = [:]
        guard let currentUserID else { return }

        await readCache(for: currentUserID)
        observeTask = Task { @MainActor [weak self] in
            for await change in LocalStoreChanges.changes(in: .topics) {
                guard change.ownerUserID == currentUserID else { continue }
                guard let self, self.currentUserID == currentUserID else { return }
                await self.readCache(for: currentUserID)
            }
        }
        await refreshOverview()
    }

    /// One read of the overview, for pull to refresh and the first launch before the
    /// live feed has delivered.
    func refreshOverview() async {
        guard let currentUserID else { return }
        guard let gateway else {
            overviewFailure = .other
            return
        }
        do {
            let overview = try await gateway.loadOverview()
            await take(overview, for: currentUserID)
        } catch {
            guard self.currentUserID == currentUserID, !Task.isCancelled, !error.isCancellation else { return }
            overviewFailure = PaeoniaFailure(error)
            if hasLoadedOverview { notice = .loadFailed(PaeoniaFailure(error)) }
        }
    }

}

extension TopicsViewModel {
    // MARK: - Overview

    /// Asks the server for the overview when Search opens, because the yes to private topics can have been
    /// taken back on another phone. False when it did not answer, and then nothing changes.
    func checkOverviewForSearch() async -> Bool {
        guard let gateway, let currentUserID, let overview = try? await gateway.loadOverview(),
              self.currentUserID == currentUserID else { return false }
        await take(overview, for: currentUserID)
        return true
    }

    /// Asks the server whether the yes still stands, before the first private topic opens in this run of the app.
    private func checkPrivateTopics(toOpen key: String) async throws {
        guard let gateway, let currentUserID, topic(key)?.isPrivate == true, !hasCheckedPrivateTopics else { return }
        await take(try await gateway.loadOverview(), for: currentUserID)
    }

    /// Saves what the server just said and shows it.
    private func take(_ overview: RemoteTopicsOverview, for userID: UUID) async {
        guard currentUserID == userID else { return }
        await cache.saveOverview(overview, ownerUserID: userID)
        await readCache(for: userID)
    }

    func topic(_ key: String) -> TopicSummary? {
        overview.first { $0.id == key }
    }

    /// Every topic's name, by key.
    var titlesByKey: [String: String] {
        Dictionary(overview.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
    }

    /// The Topics card's line about what's waiting, or nil when nothing is.
    func hook(partnerName: String, unreadTopicChats: [ThreadChatSummary]) -> TopicsHook? {
        TopicsHook.make(overview: overview, unreadTopicChats: unreadTopicChats, partnerName: partnerName)
    }

    /// The topics the Topics card shows small: the ones with the most going on.
    var cardTopics: [TopicSummary] {
        let busy = overview.sorted {
            ($0.forYouCount, $0.togetherCount, -$0.sortOrder) > ($1.forYouCount, $1.togetherCount, -$1.sortOrder)
        }
        return Array(busy.prefix(3))
    }

    /// Questions added to a topic since this phone first showed it.
    func newQuestionCount(for key: String) -> Int {
        guard let seen = seenQuestionIDs[key], !seen.isEmpty, let topicItems = items[key] else { return 0 }
        return topicItems.filter { !seen.contains($0.id) && !$0.isSkipped }.count
    }

    // MARK: - One topic

    /// Starts following a topic, once. Its screen calls this when it appears.
    func open(_ key: String) {
        guard followTasks[key] == nil, currentUserID != nil else { return }
        followTasks[key] = Task { @MainActor [weak self] in
            await self?.follow(key)
            // Whoever cancelled this task may have stored another one here.
            guard !Task.isCancelled else { return }
            self?.followTasks[key] = nil
        }
    }

    /// Shows what the phone has, then follows the topic. Runs until the task is
    /// cancelled, the signed-in user changes, or the topic stops being open.
    func follow(_ key: String) async {
        guard let gateway, let currentUserID else { return }
        if items[key] == nil {
            do {
                try await checkPrivateTopics(toOpen: key)
                let detail = try await gateway.loadTopic(key: key)
                guard self.currentUserID == currentUserID else { return }
                await store(detail, ownerUserID: currentUserID)
                failedTopics[key] = nil
            } catch {
                guard !error.isCancellation, self.currentUserID == currentUserID else { return }
                if items[key] == nil {
                    failedTopics[key] = PaeoniaFailure(error)
                } else {
                    notice = .loadFailed(PaeoniaFailure(error))
                }
            }
        }
        for await detail in gateway.topicUpdates(key: key) {
            guard !Task.isCancelled, self.currentUserID == currentUserID else { return }
            await receive(detail, ownerUserID: currentUserID)
        }
    }

    /// Tries a failed first read again.
    func retry(_ key: String) {
        failedTopics[key] = nil
        followTasks[key]?.cancel()
        followTasks[key] = nil
        open(key)
    }

    func sections(for key: String) -> TopicSections {
        let isSending = { [dailyChallenge] (id: UUID) in dailyChallenge?.isSending(id) ?? false }
        let hasNewFromPartner = { [dailyChallenge] (question: DailyChallengeQuestion) in
            dailyChallenge?.hasNewFromPartner(question) ?? false
        }
        return TopicSections(
            items: displayedItems(for: key),
            isSending: isSending,
            hasNewFromPartner: hasNewFromPartner,
            attentionDate: { [dailyChallenge] in dailyChallenge?.attentionDate(for: $0) }
        )
    }

    /// The questions waiting for this person in every topic but a private one, for the
    /// Questions tab's list. A question leaves it once it is answered and the partner's
    /// answer and messages are opened, and then shows only in its topic. A new partner
    /// message brings it back. Private topics stay inside their topic,
    /// because the Questions tab is often open where others see it.
    var waitingQuestions: [DailyChallengeQuestion] {
        overview.filter { !$0.isPrivate }.flatMap { topic in
            sections(for: topic.id).waiting.map(\.question)
        }
    }

    /// Follows every topic with something waiting, an answer or an unread message, so
    /// `waitingQuestions` has its questions before the topic is opened. Private ones
    /// are left until opened.
    func followWaitingTopics() {
        let unreadChatTopics = Set(dailyChallenge?.unreadChats.compactMap(\.topicKey) ?? [])
        for topic in overview where !topic.isPrivate
            && (topic.forYouCount > 0 || unreadChatTopics.contains(topic.id)) {
            open(topic.id)
        }
    }

    /// The topic's questions with skips this phone sent but the server hasn't confirmed.
    func displayedItems(for key: String) -> [TopicQuestionItem] {
        (items[key] ?? []).map { item in
            guard let pending = pendingSkips[item.id], pending != item.isSkipped else { return item }
            return TopicQuestionItem(question: item.question, sortOrder: item.sortOrder, isSkipped: pending)
        }
    }

    /// The topic screen showed these questions, so later ones count as new.
    func markShown(_ key: String) {
        guard let currentUserID, let topicItems = items[key], !topicItems.isEmpty else { return }
        let ids = Set(topicItems.map(\.id))
        guard !(seenQuestionIDs[key] ?? []).isSuperset(of: ids) else { return }
        seenQuestionIDs[key, default: []].formUnion(ids)
        let cache = cache
        Task { await cache.markSeen(ids, topicKey: key, ownerUserID: currentUserID) }
    }

    /// The next question to answer in the question's topic, after it.
    func nextQuestion(after question: DailyChallengeQuestion) -> DailyChallengeQuestion? {
        guard let key = question.topicKey else { return nil }
        return sections(for: key).next(after: question.id)?.question
    }

    // MARK: - Skipping

    /// Puts a question aside for both partners, or brings it back. Shows at once and
    /// goes back if the server refuses.
    func setSkipped(_ question: DailyChallengeQuestion, skipped: Bool) async {
        guard let gateway else { return }
        pendingSkips[question.id] = skipped
        do {
            try await gateway.setSkipped(questionID: question.questionID, skipped: skipped)
            // The live read may still carry the state from before, so the override
            // stays until a read made after the skip. The partner may already have
            // brought the question back by answering it, and that read decides.
            acknowledgedSkips.insert(question.id)
            if let key = question.topicKey, let currentUserID,
               let detail = try? await gateway.loadTopic(key: key), self.currentUserID == currentUserID {
                await store(detail, ownerUserID: currentUserID)
            }
        } catch {
            guard !error.isCancellation else { return }
            pendingSkips[question.id] = nil
            notice = .skipFailed(PaeoniaFailure(error))
        }
    }

    func dismissNotice() {
        notice = nil
    }

    // MARK: - Private topics

    /// The private topics on the shelf (Flirt). Their answers are more intimate than
    /// the rest of the app, so a person answers there only after saying yes.
    var privateTopics: [TopicSummary] {
        overview.filter(\.isPrivate)
    }

    /// The private topics' names as one phrase, such as "Flirt", for copy that names them.
    var privateTopicsName: String {
        ListFormatter.localizedString(byJoining: privateTopics.map(\.title))
    }

    /// Whether the app asks before it opens this topic.
    func needsPrivateTopicsConsent(toOpen key: String) -> Bool {
        topic(key)?.isPrivate == true && !hasPrivateTopicsConsent
    }

    /// Saves this person's yes to answering private topics, or takes it back. Taking
    /// it back deletes their answers there and their messages about them on the
    /// server, and this phone forgets its copies and drafts. Both need a connection,
    /// so the phone never shows a choice the server does not have. Returns nil once
    /// the server has it, or why it did not get there, and then nothing changed.
    func setPrivateTopicsConsent(_ consents: Bool) async -> PaeoniaFailure? {
        guard let gateway, let currentUserID, !isSavingPrivateTopicsConsent else { return .other }
        isSavingPrivateTopicsConsent = true
        defer { isSavingPrivateTopicsConsent = false }
        do {
            try await gateway.setPrivateTopicsConsent(consents, notice: Self.privateTopicsNoticeVersion)
        } catch {
            return PaeoniaFailure(error)
        }
        guard self.currentUserID == currentUserID else { return nil }
        // The counts change when answers are deleted, so read them again. If that
        // read fails, the saved copy still gets the new answer.
        var updated = try? await gateway.loadOverview()
        if updated == nil, let remoteOverview {
            updated = RemoteTopicsOverview(topics: remoteOverview.topics, privateTopicsConsented: consents)
        }
        guard let updated else { return nil }
        await take(updated, for: currentUserID)
        return nil
    }

    /// Takes the private topics' questions, answers and drafts off this phone. Opening
    /// one again reads it from the server.
    private func forgetPrivateTopics() {
        for topic in privateTopics {
            for item in items[topic.id] ?? [] where dailyChallenge?.answerDrafts[item.id] != nil {
                dailyChallenge?.removeStagedMedia(for: item.id)
                dailyChallenge?.clearDraft(for: item.id)
            }
            close(topic.id)
        }
    }

    // MARK: - Finished moment

    func finishCelebration() {
        guard let key = celebratingTopicKey, let currentUserID else {
            celebratingTopicKey = nil
            return
        }
        celebratingTopicKey = nil
        celebratedTopicKeys.insert(key)
        let cache = cache
        Task { await cache.markCelebrated(topicKey: key, ownerUserID: currentUserID) }
    }

    // MARK: - Chat from elsewhere

    /// A topic question's page, opened from a chat notification, a search result or a starred question,
    /// read from the server when the phone doesn't have it. Only a question with a chat says which topic
    /// it is in. Without a `topicKey`, the topics both have answered in are read.
    func chatQuestion(questionID: UUID, topicKey: String?) async -> DailyChallengeQuestion? {
        let key = topicKey ?? details.first { $1.questions.contains { $0.questionID == questionID } }?.key
        if let question = key.flatMap({ items[$0] })?.first(where: { $0.question.questionID == questionID })?.question,
           question.isChatAvailable {
            return question
        }
        let keys = key.map { [$0] } ?? overview.filter { $0.togetherCount > 0 }.map(\.id)
        guard let currentUserID, let detail = await topic(with: questionID, among: keys) else { return nil }
        await receive(detail, ownerUserID: currentUserID)
        // The page then follows the partner's answers in this topic.
        open(detail.topic.topicKey)
        let question = items[detail.topic.topicKey]?.first { $0.question.questionID == questionID }?.question
        return question?.isChatAvailable == true ? question : nil
    }

    private func topic(with questionID: UUID, among keys: [String]) async -> RemoteTopicDetail? {
        guard let gateway else { return nil }
        return await withTaskGroup(of: RemoteTopicDetail?.self) { group in
            for key in keys {
                group.addTask { try? await gateway.loadTopic(key: key) }
            }
            for await detail in group where detail?.questions.contains(where: { $0.questionID == questionID }) == true {
                group.cancelAll()
                return detail
            }
            return nil
        }
    }

    // MARK: - Reading

    private func readCache(for userID: UUID) async {
        let document = await cache.document(ownerUserID: userID)
        guard currentUserID == userID else { return }
        seenQuestionIDs = document.seenQuestionIDs
        celebratedTopicKeys = document.celebratedTopicKeys
        // Topics show only once the overview says which ones exist.
        guard let overview = document.overview else { return }
        apply(overview, isChecked: document.checkedAt != nil)
        for (key, detail) in document.details {
            let mayShow = !detail.topic.isPrivate || document.showsPrivateTopic(readAt: document.detailReadAt?[key])
            applyDetail(detail, mayShow: mayShow)
        }
    }

    private func apply(_ remote: RemoteTopicsOverview, isChecked: Bool) {
        // Taken back here or on another phone.
        let tookConsentBack = hasPrivateTopicsConsent && !remote.privateTopicsConsented
        remoteOverview = remote
        overview = remote.topics.map { TopicSummary($0, locale: locale) }.sorted { $0.sortOrder < $1.sortOrder }
        hasPrivateTopicsConsent = remote.privateTopicsConsented
        hasLoadedOverview = true
        overviewFailure = nil
        if tookConsentBack {
            forgetPrivateTopics()
        }
        if !remote.privateTopicsConsented {
            let archive = searchArchive
            Task { await archive.forgetPrivateTopics() }
        }
        // A topic that left the shelf leaves the phone: its questions, answers and
        // saved copy.
        let closed = Set(details.keys).union(items.keys).union(followTasks.keys).subtracting(openTopicKeys)
        for key in closed {
            close(key)
        }
        followWaitingTopics()
        if isChecked, !hasCheckedPrivateTopics {
            hasCheckedPrivateTopics = true
            // One that was opened before the server answered opens by itself now.
            for topic in privateTopics where failedTopics[topic.id] != nil { retry(topic.id) }
        }
    }

    /// A private topic stays on the shelf after consent is withdrawn. Its old details must
    /// stay closed, even if the same cache read that told us about the change still has them.
    private var openTopicKeys: Set<String> {
        Set(overview.filter { !$0.isPrivate || hasPrivateTopicsConsent }.map(\.id))
    }

    private func close(_ key: String) {
        followTasks[key]?.cancel()
        followTasks[key] = nil
        details[key] = nil
        items[key] = nil
        failedTopics[key] = nil
        dailyChallenge?.setTopicQuestions([], topicKey: key)
        if let currentUserID {
            let cache = cache
            Task { await cache.removeDetail(topicKey: key, ownerUserID: currentUserID) }
        }
    }

    /// Shows what the server sent of a topic. One from a private topic that can't be checked stays out.
    private func receive(_ detail: RemoteTopicDetail, ownerUserID: UUID) async {
        let key = detail.topic.topicKey
        guard (try? await checkPrivateTopics(toOpen: key)) != nil else { return }
        await store(detail, ownerUserID: ownerUserID)
        failedTopics[key] = nil
    }

    private func store(_ detail: RemoteTopicDetail, ownerUserID: UUID) async {
        guard openTopicKeys.contains(detail.topic.topicKey) else { return }
        await cache.saveDetail(detail, ownerUserID: ownerUserID)
        guard currentUserID == ownerUserID else { return }
        applyDetail(detail)
    }

    /// Builds a topic's questions only while the overview says it is open.
    private func applyDetail(_ detail: RemoteTopicDetail, mayShow: Bool = true) {
        let key = detail.topic.topicKey
        guard openTopicKeys.contains(key) else {
            close(key)
            return
        }
        guard mayShow else { return }
        details[key] = detail
        buildItems(for: detail)
    }

    private func rebuildAllItems() {
        for detail in details.values {
            buildItems(for: detail)
        }
    }

    private func buildItems(for detail: RemoteTopicDetail) {
        guard currentUserID != nil else { return }
        let key = detail.topic.topicKey
        // Older phones kept one copy per account. Wait for this couple's copy if an
        // earlier relationship started any of these questions.
        guard let coupleID, detail.questions.compactMap(\.row).allSatisfy({ $0.coupleID == coupleID }) else {
            items[key] = nil
            dailyChallenge?.setTopicQuestions([], topicKey: key)
            return
        }
        let built = TopicQuestionItem.items(
            from: detail,
            coupleID: coupleID,
            locale: locale
        )
        // A skip the server now reports, or one it accepted earlier, needs no local
        // override any more. This read is newer than the skip.
        for item in built where pendingSkips[item.id] == item.isSkipped || acknowledgedSkips.contains(item.id) {
            pendingSkips[item.id] = nil
            acknowledgedSkips.remove(item.id)
        }
        let wasFinished = items[key].map { Self.isFinished($0) } ?? true
        items[key] = built
        dailyChallenge?.setTopicQuestions(built.map(\.question), topicKey: key)
        if !wasFinished, Self.isFinished(built), !celebratedTopicKeys.contains(key) {
            celebratingTopicKey = key
        }
    }

    /// Every question the couple kept has both answers.
    private static func isFinished(_ items: [TopicQuestionItem]) -> Bool {
        let kept = items.filter { !$0.isSkipped }
        return !kept.isEmpty && kept.allSatisfy { $0.question.hasOwnAnswer && $0.question.hasPartnerAnswer }
    }
}
