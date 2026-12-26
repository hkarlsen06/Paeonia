import Foundation

/// Reads what Search looks through from the copies the phone already keeps for its screens: the
/// chat cache, the question rounds, today's questions, the topics, Story Chain, the letters and the
/// countdowns. It keeps no copy of its own, so the privacy purge that clears those copies clears
/// Search too, and a deleted or hidden item leaves Search when it leaves the screen that shows it.
/// `OlderHistory` adds what the copies stop before, only for the couple it was read for.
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
        older: OlderHistory = .none,
        locale: Locale = .current
    ) async -> SearchLocalContent {
        var people = names
        people.ownerUserID = ownerUserID
        var content = SearchLocalContent(people: people, memories: memories, stories: stories, locale: locale)
        guard let coupleID else { return content }
        let older = older.coupleID == coupleID ? older : .none

        let summaries = await chatService.cachedThreadSummaries(ownerUserID: ownerUserID)
            .filter { $0.coupleID == coupleID }
        let chats = await loadChats(summaries, older: older, ownerUserID: ownerUserID)
        content.chats = chats.chats

        let topics = await topicsCache.document(ownerUserID: ownerUserID)
        content.topicTitles = Self.topicTitles(topics, locale: locale)
        let questions = await loadQuestions(
            questionIDs: Set(summaries.compactMap(\.questionID)),
            topics: topics,
            older: older,
            ownerUserID: ownerUserID,
            coupleID: coupleID
        )
        content.questions = questions.questions

        let storyChain = Self.storyChain(
            await storyChainCache.document(ownerUserID: ownerUserID),
            older: older,
            ownerUserID: ownerUserID,
            coupleID: coupleID
        )
        content.storyChain = storyChain.stories
        // The mailbox can't be read while the phone is locked, and then neither can Search be used.
        let mail = (try? await mailCache.snapshot(ownerUserID: ownerUserID)) ?? MailSnapshot()
        let letters = mail.letters
        let letterIDs = Set(letters.map(\.id))
        content.letters = letters + older.letters.filter { !letterIDs.contains($0.id) }
        content.countdowns = await datesCache.dates(ownerUserID: ownerUserID).countdowns
        let mailIsPartial = mail.received.nextBefore != nil || mail.sent.nextBefore != nil
        content.historyIsPartial = !older.isComplete
            && (chats.isPartial || questions.isPartial || storyChain.isPartial || mailIsPartial)
        return content
    }

    /// Where the phone's copies end, for reading on from there.
    @concurrent
    func olderHistoryStart(ownerUserID: UUID, coupleID: UUID) async -> OlderHistoryStart {
        var start = OlderHistoryStart(coupleID: coupleID)
        let summaries = await chatService.cachedThreadSummaries(ownerUserID: ownerUserID)
            .filter { $0.coupleID == coupleID }
            .sorted { ($0.lastMessageAt ?? .distantPast) > ($1.lastMessageAt ?? .distantPast) }
        for summary in summaries {
            guard let position = await olderPosition(in: summary, ownerUserID: ownerUserID) else { continue }
            let chat = OlderHistoryStart.Chat(
                threadID: summary.threadID, subjectID: summary.subject.id, position: position
            )
            if summary.subject == .couple { start.coupleChat = chat } else { start.otherChats.append(chat) }
        }
        if let mail = try? await mailCache.snapshot(ownerUserID: ownerUserID) {
            start.letters[.received] = mail.received.nextBefore
            start.letters[.sent] = mail.sent.nextBefore
        }
        return start
    }

    /// Nil when the phone has the whole chat.
    private func olderPosition(
        in summary: ThreadChatSummary, ownerUserID: UUID
    ) async -> OlderHistoryStart.Chat.Position? {
        guard summary.lastMessageID != nil else { return nil }
        if case let .game(game) = summary.subject {
            guard let cached = await chatService.cachedGameTimeline(ownerUserID: ownerUserID, subject: game)
            else { return .game(game, nil) }
            return cached.hasMore ? .game(game, cached.nextBefore) : nil
        }
        let cached = await chatService.cachedMessages(ownerUserID: ownerUserID, subjectID: summary.subject.id)
        guard Self.isPartial(cached, of: summary) else { return nil }
        // Without its newest message, the copy may have a hole in front too.
        guard cached.contains(where: { $0.id == summary.lastMessageID }) else { return .message(nil) }
        let oldest = cached.filter { $0.delivery == .sent }
            .map { ThreadChatMessageCursor(createdAt: $0.createdAt, messageID: $0.id) }.min()
        return .message(oldest)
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
            var known = Set(cached.map(\.id))
            var messages = cached
            messages += (older.messages[summary.subject.id] ?? []).filter { known.insert($0.id).inserted }
            if let latest = summary.latestMessage, !known.contains(latest.id) { messages.append(latest) }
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
        topics: TopicsCacheDocument,
        older: OlderHistory,
        ownerUserID: UUID,
        coupleID: UUID
    ) async -> (questions: [SearchQuestion], isPartial: Bool) {
        var assembly = SearchQuestionAssembly(coupleID: coupleID)
        assembly.add(older: older)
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
        older: OlderHistory,
        ownerUserID: UUID,
        coupleID: UUID
    ) -> (stories: [SearchStoryChainStory], isPartial: Bool) {
        guard let state = document.state else { return ([], true) }
        guard state.userID == ownerUserID, state.coupleID == coupleID else { return ([], true) }
        let onPhone = [state.currentStory, state.previousStory].compactMap(\.self)
        let whole = (onPhone + older.wholeStories.filter { story in !onPhone.contains { $0.id == story.id } })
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
        let listed = older.storyChain.isEmpty ? document.historyFirstPage?.stories ?? [] : older.storyChain
        let firstLines = listed
            .filter { !wholeIDs.contains($0.id) }
            .map { SearchStoryChainStory(id: $0.id, title: $0.title, parts: [$0.firstLine], finishedAt: $0.finishedAt) }
        let finishedCount = state.game?.finishedCount ?? 0
        return (whole + firstLines, finishedCount > whole.count)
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
        add(older.questions, answers: older.answers, rank: 0)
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
