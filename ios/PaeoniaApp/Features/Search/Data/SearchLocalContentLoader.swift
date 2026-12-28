import Foundation

/// Reads what Search looks through from the copies the phone already keeps for its screens: the
/// chat cache, the question rounds, today's questions, the topics, Story Chain, the letters and the
/// countdowns. It keeps no copy of its own, so the privacy purge that clears those copies clears
/// Search too, and a deleted or hidden item leaves Search when it leaves the screen that shows it.
/// `OlderHistory` adds what the copies stop before, only for the couple it was read for. The same
/// purge clears its archive.
nonisolated struct SearchLocalContentLoader: Sendable {
    let chatService: any ThreadChatServicing
    let snapshotCache: any DailyChallengeSnapshotCaching
    var topicsCache: any TopicsCaching = FileTopicsCache.shared
    var storyChainCache: any StoryChainCaching = FileStoryChainCache.shared
    var mailCache: any MailCaching = FileMailCache.shared
    var datesCache: any CoupleDatesCaching = FileCoupleDatesCache.shared

    /// Only the signed-in person's copies, and only those of the current couple, are read.
    @concurrent
    func load(
        ownerUserID: UUID,
        coupleID: UUID?,
        names: SearchNames = SearchNames(),
        memories: [MemoryRecord],
        stories: [Story],
        rounds: [RemoteGuessMySpotRound] = [],
        older: OlderHistory = .none,
        topics check: TopicsCheck = .pending,
        photos: [UUID: PhotoContents] = [:],
        locale: Locale = .current
    ) async -> SearchLocalContent {
        var content = SearchLocalContent(people: names, stories: stories, locale: locale)
        content.people.ownerUserID = ownerUserID
        guard let coupleID else { return content }
        content.memories = memories.filter { $0.snapshot.coupleID == coupleID }
        content.photos = photos
        content.rounds = rounds
        content.seenAnswers = await chatService.seenPartnerAnswers(ownerUserID: ownerUserID)
        let older = older.coupleID == coupleID ? older : .none
        let topics = await topicsCache.document(ownerUserID: ownerUserID)
        let shownTopics = Self.newest(of: topics, and: older.rest.topics, seen: content.seenAnswers).filter {
            // Either yes can have been taken back on another phone, so what is private waits for the check, and
            // for its topic to be read after it. Without an answer it stays out, and stays on the phone.
            !$0.isPrivate || (check == .answered && topics.showsPrivateTopic(readAt: $0.readAt))
        }

        let summaries = await chatService.cachedThreadSummaries(ownerUserID: ownerUserID)
            .filter { $0.coupleID == coupleID && $0.isOpen(in: shownTopics) }
        let chats = await loadChats(summaries, older: older, ownerUserID: ownerUserID)
        content.chats = chats.chats

        content.topicTitles = Self.topicTitles(topics, locale: locale)
        let questions = await loadQuestions(
            questionIDs: Set(summaries.compactMap(\.questionID)),
            topics: shownTopics,
            older: older,
            ownerUserID: ownerUserID,
            coupleID: coupleID
        )
        content.questions = questions.questions

        let storyChain = Self.storyChain(
            await storyChainCache.document(ownerUserID: ownerUserID),
            older: older, ownerUserID: ownerUserID, coupleID: coupleID
        )
        content.storyChain = storyChain.stories
        // The mailbox can't be read while the phone is locked, and then neither can Search be used.
        let mail = (try? await mailCache.snapshot(ownerUserID: ownerUserID)) ?? MailSnapshot()
        let letters = mail.letters
        let letterIDs = Set(letters.map(\.id))
        content.letters = letters + older.rest.letters.filter { !letterIDs.contains($0.id) }
        content.countdowns = await datesCache.dates(ownerUserID: ownerUserID).countdowns
        let mailIsPartial = mail.received.nextBefore != nil || mail.sent.nextBefore != nil
        content.historyIsPartial = !older.isComplete
            && (Self.isPartial(topics, check) || chats.isPartial || questions.isPartial || storyChain.isPartial
                || mailIsPartial)
        return content
    }

    /// What the phone's copies stop before.
    @concurrent
    func olderHistoryStart(
        ownerUserID: UUID, coupleID: UUID, topics check: TopicsCheck = .pending
    ) async -> OlderHistoryStart {
        var start = OlderHistoryStart(owner: HistoryArchive.Owner(userID: ownerUserID, coupleID: coupleID))
        let overview = await topicsCache.document(ownerUserID: ownerUserID).overview
        // A chat left out here leaves the archive, so before the check only a known no leaves one out.
        let hasConsent = overview?.privateTopicsConsented ?? (check == .pending)
        if check == .answered, let overview {
            start.topics = overview.topics.filter { $0.hasOwnAnswers && (hasConsent || !$0.isPrivate) }
        }
        start.seenAnswers = await chatService.seenPartnerAnswers(ownerUserID: ownerUserID)
        let summaries = await chatService.cachedThreadSummaries(ownerUserID: ownerUserID)
            .filter { $0.coupleID == coupleID && (hasConsent || $0.isPrivateTopic != true) }
            .sorted { ($0.lastMessageAt ?? .distantPast) > ($1.lastMessageAt ?? .distantPast) }
        start.knowsChats = !summaries.isEmpty
        for summary in summaries {
            let copy = await copy(of: summary, ownerUserID: ownerUserID)
            let chat = OlderHistoryStart.Chat(
                threadID: summary.threadID, subject: summary.subject, updatedAt: summary.updatedAt,
                hasCopy: !copy.words.isEmpty
            )
            if copy.isWhole {
                if chat.hasCopy { start.wholeChats.append(chat) }
            } else if summary.subject == .couple {
                start.coupleChat = chat
            } else {
                start.otherChats.append(chat)
            }
        }
        if let mail = try? await mailCache.snapshot(ownerUserID: ownerUserID) {
            start.letters[.received] = mail.received.nextBefore
            start.letters[.sent] = mail.sent.nextBefore
        }
        return start
    }

    /// Reads a chat the phone has all of again, into the copy its screen opens. A message somebody took back
    /// while the chat was closed then loses its words and files there, and the screens are told.
    @concurrent
    func readAgain(_ chat: OlderHistoryStart.Chat, ownerUserID: UUID) async throws {
        let before = await words(in: chat.subject, ownerUserID: ownerUserID)
        if case let .game(game) = chat.subject {
            try await chatService.refreshGameTimeline(ownerUserID: ownerUserID, subject: game)
        } else {
            _ = try await chatService.refreshNewestMessages(
                ownerUserID: ownerUserID, subjectID: chat.subject.id, threadID: chat.threadID
            )
        }
        guard await words(in: chat.subject, ownerUserID: ownerUserID) != before else { return }
        LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
    }

    private func messages(in subject: ThreadChatSubject, ownerUserID: UUID) async -> [ThreadChatMessage] {
        if case let .game(game) = subject {
            return await chatService.cachedGameTimeline(ownerUserID: ownerUserID, subject: game)?.messages ?? []
        }
        return await chatService.cachedMessages(ownerUserID: ownerUserID, subjectID: subject.id)
    }

    /// The texts a search can find in the phone's own copy of a chat, by message.
    private func words(in subject: ThreadChatSubject, ownerUserID: UUID) async -> [UUID: String] {
        Self.words(of: await messages(in: subject, ownerUserID: ownerUserID))
    }

    private static func words(of messages: [ThreadChatMessage]) -> [UUID: String] {
        Dictionary(messages.filter { !$0.isDeleted }.map { ($0.id, $0.body) }, uniquingKeysWith: { first, _ in first })
    }

    /// What the phone has of a chat, and whether that is all of it.
    private func copy(
        of summary: ThreadChatSummary, ownerUserID: UUID
    ) async -> (words: [UUID: String], isWhole: Bool) {
        if case let .game(game) = summary.subject {
            let timeline = await chatService.cachedGameTimeline(ownerUserID: ownerUserID, subject: game)
            let isWhole = summary.lastMessageID == nil || timeline?.hasMore == false
            return (Self.words(of: timeline?.messages ?? []), isWhole)
        }
        let cached = await chatService.cachedMessages(ownerUserID: ownerUserID, subjectID: summary.subject.id)
        return (Self.words(of: cached), !Self.isPartial(cached, of: summary))
    }

    /// Without the newest message, or with a full page or more, older messages may be on the
    /// server only.
    private static func isPartial(_ cached: [ThreadChatMessage], of summary: ThreadChatSummary) -> Bool {
        guard let newest = summary.lastMessageID else { return false }
        return !cached.contains { $0.id == newest } || cached.count >= ThreadChatMessage.pageSize
    }

    private func loadChats(
        _ summaries: [ThreadChatSummary],
        older: OlderHistory,
        ownerUserID: UUID
    ) async -> (chats: [SearchChat], isPartial: Bool) {
        let deletions = await chatService.pendingDeletions(ownerUserID: ownerUserID, subjectID: nil)
        var chats: [SearchChat] = []
        var isPartial = false
        for summary in summaries {
            let cached: [ThreadChatMessage]
            if case let .game(game) = summary.subject {
                let timeline = await chatService.cachedGameTimeline(ownerUserID: ownerUserID, subject: game)
                cached = timeline?.messages ?? []
                if timeline?.hasMore != false { isPartial = true }
            } else {
                cached = await chatService.cachedMessages(ownerUserID: ownerUserID, subjectID: summary.subject.id)
                if Self.isPartial(cached, of: summary) { isPartial = true }
            }
            if summary.lastMessageUnreadable == true || cached.contains(where: { $0.unreadable == true }) {
                isPartial = true
            }
            // The phone's own copy is the newest, so it wins over an older read of the same message.
            var messages = cached.filter { $0.belongs(to: summary.coupleID, threadID: summary.threadID) }
            var known = Set(messages.map(\.id))
            messages += (older.messages[summary.subject.id] ?? []).filter {
                $0.belongs(to: summary.coupleID, threadID: summary.threadID) && known.insert($0.id).inserted
            }
            if let latest = summary.latestMessage, !known.contains(latest.id) { messages.append(latest) }
            // The history read can learn of a deletion before the chat or its preview refreshes.
            if !older.takenBackIDs.isEmpty { messages.removeAll { older.takenBackIDs.contains($0.id) } }
            messages.sort { ($0.createdAt, $0.id.uuidString) < ($1.createdAt, $1.id.uuidString) }
            chats.append(SearchChat(
                summary: summary,
                messages: ThreadChatMessage.applyingDeletions(messages, deletions: deletions)
            ))
        }
        return (chats, isPartial)
    }

    private func loadQuestions(
        questionIDs: Set<UUID>,
        topics: [ArchivedTopic],
        older: OlderHistory,
        ownerUserID: UUID,
        coupleID: UUID
    ) async -> (questions: [SearchQuestion], isPartial: Bool) {
        var assembly = SearchQuestionAssembly(coupleID: coupleID)
        assembly.add(older: older)
        for topic in topics { assembly.add(topic: topic) }
        var isPartial = false
        for questionID in questionIDs {
            if let rounds = await chatService.cachedRounds(ownerUserID: ownerUserID, questionID: questionID) {
                assembly.add(rounds: rounds)
            } else {
                isPartial = true
            }
        }
        if let snapshot = snapshotCache.load(ownerUserID: ownerUserID) {
            assembly.add(snapshot: snapshot)
            // The phone keeps today's questions only. Earlier days whose page was never opened
            // here are on the server only.
            let hasEarlierDays = (snapshot.streak?.longestCount ?? 0) > 0
                || snapshot.questions.contains { !$0.isCurrentDay }
            if hasEarlierDays {
                isPartial = true
            }
        } else {
            isPartial = true
        }
        return (assembly.questions, isPartial)
    }

    /// Each topic from the copy that was read last: the one its screen follows or the one Search read.
    private static func newest(
        of document: TopicsCacheDocument, and archived: [String: ArchivedTopic], seen: Set<UUID>
    ) -> [ArchivedTopic] {
        let onScreen = document.details.map { key, detail in
            (key, ArchivedTopic(detail, seen: seen, readAt: document.detailReadAt?[key] ?? .distantPast))
        }
        return Array(archived.merging(onScreen) { $0.readAt > $1.readAt ? $0 : $1 }.values)
    }

    /// The phone can't tell whether a topic changed, so it may lack something until all are read.
    private static func isPartial(_ topics: TopicsCacheDocument, _ check: TopicsCheck) -> Bool {
        guard let overview = topics.overview else { return true }
        let readsPrivate = check != .pending && overview.privateTopicsConsented
        return overview.topics.contains { $0.hasOwnAnswers && (readsPrivate || !$0.isPrivate) }
    }

    private static func topicTitles(_ document: TopicsCacheDocument, locale: Locale) -> [String: String] {
        let topics = (document.overview?.topics ?? []) + document.details.values.map(\.topic)
        let norwegian = locale.prefersNorwegianTopicCopy
        return Dictionary(
            topics.map { ($0.topicKey, norwegian ? $0.titleNB : $0.titleEN) },
            uniquingKeysWith: { first, _ in first }
        )
    }

    /// The finished stories. The current and the previous story have every line on the phone,
    /// the first page of "Our stories" only titles and first lines.
    private static func storyChain(
        _ document: StoryChainLocalDocument,
        older: OlderHistory,
        ownerUserID: UUID,
        coupleID: UUID
    ) -> (stories: [SearchStoryChainStory], isPartial: Bool) {
        // Search can read this couple's archive before the Games tab has ever opened. Only the
        // game's own copies need its state to tell us whose they are.
        let state = document.state
        if let state, state.userID != ownerUserID || state.coupleID != coupleID { return ([], true) }
        let onPhone = [state?.currentStory, state?.previousStory].compactMap(\.self)
        let whole = (onPhone + older.rest.wholeStories.filter { story in !onPhone.contains { $0.id == story.id } })
            .filter { $0.state == .finished }
            .map { story in
                SearchStoryChainStory(
                    id: story.id,
                    title: story.title,
                    parts: [story.openingText].compactMap(\.self) + story.lines.map(\.text),
                    finishedAt: story.finishedAt ?? story.updatedAt
                )
            }
        let wholeIDs = Set(whole.map(\.id))
        let recent = state == nil ? [] : document.historyFirstPage?.stories ?? []
        let recentIDs = Set(recent.map(\.id))
        let listed = recent + older.rest.storyChain.filter { !recentIDs.contains($0.id) }
        let firstLines = listed
            .filter { !wholeIDs.contains($0.id) }
            .map { SearchStoryChainStory(id: $0.id, title: $0.title, parts: [$0.firstLine], finishedAt: $0.finishedAt) }
        let finishedCount = state?.game?.finishedCount ?? 0
        return (whole + firstLines, state == nil || finishedCount > whole.count)
    }
}

/// Puts each question's rounds together from the copies that hold them. Each round comes whole
/// from one copy: today's questions, then the question's page, then the topic, then the older
/// answers read for Search, since the first follows the server live. An answer removed in that copy
/// does not come back from another.
private nonisolated struct SearchQuestionAssembly {
    let coupleID: UUID
    private struct Round {
        /// Which copy it came from. A higher rank wins.
        let rank: Int
        let row: DailyQuestionRow
        let answers: [DailyAnswerDetailRow]
    }

    private var rounds: [UUID: Round] = [:]

    init(coupleID: UUID) {
        self.coupleID = coupleID
    }

    mutating func add(older: OlderHistory) {
        add(older.rest.questions, answers: older.rest.answers, rank: 0)
    }

    mutating func add(snapshot: DailyChallengeRemoteSnapshotRow) {
        add(snapshot.questions, answers: snapshot.answerDetails, rank: 3)
    }

    mutating func add(rounds row: DailyQuestionChatRoundsRow) {
        guard row.isForCouple(coupleID) else { return }
        add(row.questions, answers: row.answerDetails, rank: 2)
    }

    mutating func add(topic: ArchivedTopic) {
        add(topic.questions, answers: topic.answers, rank: 1)
    }

    private mutating func add(_ rows: [DailyQuestionRow], answers: [DailyAnswerDetailRow], rank: Int) {
        let answersByInstance = Dictionary(grouping: answers, by: \.instanceID)
        for row in rows where row.coupleID == coupleID {
            if let kept = rounds[row.instanceID], kept.rank >= rank { continue }
            let roundAnswers = answersByInstance[row.instanceID] ?? []
            rounds[row.instanceID] = Round(rank: rank, row: row, answers: roundAnswers)
        }
    }

    var questions: [SearchQuestion] {
        Dictionary(grouping: rounds.values, by: \.row.questionID).map { questionID, rounds in
            let ordered = rounds.sorted { $0.row.startsAt < $1.row.startsAt }
            return SearchQuestion(
                questionID: questionID,
                rounds: ordered.map(\.row),
                answers: ordered.flatMap(\.answers)
            )
        }
    }
}

private nonisolated extension ThreadChatSummary {
    /// Not about a private topic, or about a question there that both have answered.
    func isOpen(in topics: [ArchivedTopic]) -> Bool {
        isPrivateTopic != true || topics.contains { topic in
            topic.isPrivate && topic.questions.contains { $0.questionID == questionID && $0.partnerAnswerID != nil }
        }
    }

    /// The newest message, which the summary holds even before the chat was opened on this phone.
    var latestMessage: ThreadChatMessage? {
        guard lastMessageUnreadable != true, let lastMessageID, let lastMessageAt, let lastMessageSenderUserID,
              lastMessageCall == nil, lastMessageTalk == nil, lastMessageLocationAsk == nil,
              lastMessageBody?.isEmpty == false
        else { return nil }
        return ThreadChatMessage(
            id: lastMessageID,
            threadID: threadID,
            subjectID: subject.id,
            senderUserID: lastMessageSenderUserID,
            body: lastMessageBody ?? "",
            createdAt: lastMessageAt,
            clientOperationID: nil,
            delivery: .sent
        )
    }
}
