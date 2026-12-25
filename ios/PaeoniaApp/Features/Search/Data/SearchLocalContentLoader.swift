import Foundation

/// Reads what Search looks through from the copies the phone already keeps for its screens: the
/// chat cache, the question rounds, today's questions, the topics and Story Chain. It keeps no
/// copy of its own, so the privacy purge that clears those copies clears Search too, and a
/// deleted or hidden item leaves Search when it leaves the screen that shows it.
nonisolated struct SearchLocalContentLoader: Sendable {
    let chatService: any ThreadChatServicing
    let snapshotCache: any DailyChallengeSnapshotCaching
    var topicsCache: any TopicsCaching = FileTopicsCache.shared
    var storyChainCache: any StoryChainCaching = FileStoryChainCache.shared

    /// Only the signed-in person's copies, and only those of the current couple, are read.
    @concurrent
    func load(
        ownerUserID: UUID,
        coupleID: UUID?,
        memories: [MemoryRecord],
        stories: [Story],
        locale: Locale = .current
    ) async -> SearchLocalContent {
        var content = SearchLocalContent(memories: memories, stories: stories, locale: locale)
        guard let coupleID else { return content }

        let summaries = await chatService.cachedThreadSummaries(ownerUserID: ownerUserID)
            .filter { $0.coupleID == coupleID }
        let chats = await loadChats(summaries, ownerUserID: ownerUserID)
        content.chats = chats.chats

        let topics = await topicsCache.document(ownerUserID: ownerUserID)
        content.topicTitles = Self.topicTitles(topics, locale: locale)
        let questions = await loadQuestions(
            questionIDs: Set(summaries.compactMap(\.questionID)),
            topics: topics,
            ownerUserID: ownerUserID,
            coupleID: coupleID
        )
        content.questions = questions.questions

        let storyChain = Self.storyChain(
            await storyChainCache.document(ownerUserID: ownerUserID),
            ownerUserID: ownerUserID,
            coupleID: coupleID
        )
        content.storyChain = storyChain.stories
        content.historyIsPartial = chats.isPartial || questions.isPartial || storyChain.isPartial
        return content
    }

    private func loadChats(
        _ summaries: [ThreadChatSummary],
        ownerUserID: UUID
    ) async -> (chats: [SearchChat], isPartial: Bool) {
        let deletions = await chatService.pendingDeletions(ownerUserID: ownerUserID, subjectID: nil)
        var chats: [SearchChat] = []
        var isPartial = false
        for summary in summaries where summary.isSearched {
            let cached = await chatService.cachedMessages(ownerUserID: ownerUserID, subjectID: summary.subject.id)
            var messages = cached
            if let latest = summary.latestMessage, !cached.contains(where: { $0.id == latest.id }) {
                messages.append(latest)
            }
            // Without the newest message, or with a full page or more, older messages may be on
            // the server only.
            let lacksNewest = messages.count != cached.count
            if summary.lastMessageUnreadable == true || cached.contains(where: { $0.unreadable == true }) {
                isPartial = true
            } else if summary.lastMessageID != nil, lacksNewest || cached.count >= ThreadChatMessage.pageSize {
                isPartial = true
            }
            chats.append(SearchChat(
                summary: summary,
                messages: ThreadChatMessage.applyingDeletions(messages, deletions: deletions)
            ))
        }
        return (chats, isPartial)
    }

    private func loadQuestions(
        questionIDs: Set<UUID>,
        topics: TopicsCacheDocument,
        ownerUserID: UUID,
        coupleID: UUID
    ) async -> (questions: [SearchQuestion], isPartial: Bool) {
        var assembly = SearchQuestionAssembly(coupleID: coupleID)
        for detail in topics.details.values {
            assembly.add(topic: detail)
        }
        var isPartial = topics.overview.map { overview in
            overview.topics.contains { $0.togetherCount > 0 && topics.details[$0.topicKey] == nil }
        } ?? false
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
        ownerUserID: UUID,
        coupleID: UUID
    ) -> (stories: [SearchStoryChainStory], isPartial: Bool) {
        guard let state = document.state else { return ([], true) }
        guard state.userID == ownerUserID, state.coupleID == coupleID else { return ([], true) }
        let whole = [state.currentStory, state.previousStory].compactMap(\.self)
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
        let firstLines = (document.historyFirstPage?.stories ?? [])
            .filter { !wholeIDs.contains($0.id) }
            .map { SearchStoryChainStory(id: $0.id, title: $0.title, parts: [$0.firstLine], finishedAt: $0.finishedAt) }
        let finishedCount = state.game?.finishedCount ?? 0
        return (whole + firstLines, finishedCount > whole.count)
    }
}

/// Puts each question's rounds together from the copies that hold them. Each round comes whole
/// from one copy: today's questions, then the question's page, then the topic, since the first
/// follows the server live. An answer removed in that copy does not come back from another.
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

    mutating func add(snapshot: DailyChallengeRemoteSnapshotRow) {
        add(snapshot.questions, answers: snapshot.answerDetails, rank: 3)
    }

    mutating func add(rounds row: DailyQuestionChatRoundsRow) {
        guard row.isForCouple(coupleID) else { return }
        add(row.questions, answers: row.answerDetails, rank: 2)
    }

    mutating func add(topic detail: RemoteTopicDetail) {
        let rows = detail.questions.compactMap { question -> DailyQuestionRow? in
            guard var row = question.row else { return nil }
            if row.topicKey == nil { row.topicKey = detail.topic.topicKey }
            return row
        }
        add(rows, answers: detail.answerDetails, rank: 1)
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
    /// A chat whose messages Search shows. The couple chat and game chats have no page Search opens.
    var isSearched: Bool {
        switch subject {
        case .question, .memory, .story: true
        case .couple, .game: false
        }
    }

    /// The newest message, which the summary holds even before the chat was opened on this phone.
    var latestMessage: ThreadChatMessage? {
        guard lastMessageUnreadable != true, let lastMessageID, let lastMessageAt, let lastMessageSenderUserID,
              lastMessageCall == nil, lastMessageTalk == nil, lastMessageLocationAsk == nil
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
