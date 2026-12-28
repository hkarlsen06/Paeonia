import Foundation

/// What the couple shared that comes before this phone's own copies: the pages its screens have not
/// loaded. Search holds it while it is open, and `HistoryArchive` keeps it sealed in between.
nonisolated struct OlderHistory: Sendable {
    let coupleID: UUID?
    /// By the chat's subject, in no particular order.
    fileprivate(set) var messages: [UUID: [ThreadChatMessage]] = [:]
    fileprivate(set) var takenBackIDs: Set<UUID> = []
    fileprivate(set) var rest = HistoryArchive.Rest()
    /// Everything there is was read, or is known to be as it was.
    var isComplete = false

    static let none = OlderHistory(coupleID: nil)

    init(coupleID: UUID?, messages: [UUID: [ThreadChatMessage]] = [:], isComplete: Bool = false) {
        self.coupleID = coupleID
        self.messages = messages
        self.isComplete = isComplete
    }
}

/// Whether the server has said, since Search opened, which topics there are and whether this person still
/// says yes to the private ones.
nonisolated enum TopicsCheck: Sendable {
    case pending, answered, failed
}

/// What a read of older history goes through.
nonisolated enum OlderHistoryPart: Sendable {
    case everything
    /// Only the chats that changed since they were last read. It asks for nothing while none did.
    case chats
}

/// What this phone's own copies stop before.
nonisolated struct OlderHistoryStart: Sendable {
    struct Chat: Sendable {
        let threadID: UUID
        let subject: ThreadChatSubject
        /// Moves with every change in the chat.
        let updatedAt: Date
        /// The phone's own copy has messages that can be read.
        var hasCopy = false
    }

    let owner: HistoryArchive.Owner
    /// The couple chat, which holds the most.
    var coupleChat: Chat?
    /// The others, newest first.
    var otherChats: [Chat] = []
    /// The chats the phone has from their first message to their newest. Nothing older is missing, but a
    /// message can have been taken back since the chat was last open.
    var wholeChats: [Chat] = []
    /// The phone knows which chats there are, so a chat missing here has nothing older to read.
    var knowsChats = false
    var letters: [MailboxTab: LetterCursor] = [:]
    /// The topics with an answer of this person's, without the private ones they have not said yes to.
    /// Nil when the server has not said.
    var topics: [RemoteTopicSummary]?
    /// The rounds whose partner answer was opened on this phone, which the server may not know yet.
    var seenAnswers: Set<UUID> = []

    fileprivate var chats: [Chat] { [coupleChat].compactMap(\.self) + otherChats }
}

/// Reads older history, first from this phone's archive and then from the server, which it asks only
/// for what is new or changed. It is told where to start and nothing else, so no request it makes can
/// hold what somebody searches for.
nonisolated struct OlderHistoryReader: Sendable {
    let chats: any ThreadChatGateway
    let daily: any DailyChallengeGateway
    let mail: any MailGateway
    let storyChain: any StoryChainGateway
    /// One topic, by its key.
    let topic: @Sendable (String) async throws -> RemoteTopicDetail
    /// Reads a chat the phone has all of again, into the copy its screen opens.
    let readAgain: @Sendable (OlderHistoryStart.Chat) async throws -> Void
    var archive = HistoryArchive.shared

    /// Pages of a hundred messages. Enough for thousands of messages, and a bound on what one search
    /// costs. A longer chat goes on where the last search stopped.
    var coupleChatPages = 50
    var otherChatPages = 30
    private static let letterPage = 25
    private static let letterPages = 8
    private static let storyPage = 20
    private static let storyPages = 5
    /// Stories read whole in one search, one request each. The rest have their title and first line
    /// until a later search reads them.
    private static let wholeStories = 20
    private static let topicsAtOnce = 2
    private static let wholeChatsAtOnce = 4
    /// How many pages of a chat may be lost when the app is closed while it reads.
    private static let pagesPerSave = 10

    /// Nil when the app has no server to ask, as in a developer scenario.
    static func live(
        readAgain: @escaping @Sendable (OlderHistoryStart.Chat) async throws -> Void
    ) -> OlderHistoryReader? {
        guard let client = try? PaeoniaConvexClientProvider.shared.client(), let mail = try? LiveMailGateway.live()
        else { return nil }
        return OlderHistoryReader(
            chats: LiveThreadChatGateway(client: client), daily: LiveDailyChallengeGateway(client: client),
            mail: mail, storyChain: LiveGamesGateway(client: client),
            topic: { try await LiveTopicsGateway(client: client).loadTopic(key: $0) }, readAgain: readAgain
        )
    }

    /// What earlier searches read, without asking the server.
    static func archived(from start: OlderHistoryStart, in archive: HistoryArchive = .shared) async -> OlderHistory {
        await Progress(start: start, archive: archive, purgeCount: archive.purgeCount()).history
    }

    /// The archive, then what has been read so far, now and then while it reads and once at the end.
    /// Reading stops when the caller stops listening. `purgeCount` is the archive's from before the
    /// caller checked who is signed in, so nothing is kept for somebody who left since.
    func read(
        _ part: OlderHistoryPart = .everything, from start: OlderHistoryStart, unlessPurgedSince purgeCount: Int
    ) -> AsyncStream<OlderHistory> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task(priority: .userInitiated) {
                let found = await Progress(
                    start: start, archive: archive, purgeCount: purgeCount, continuation: continuation
                )
                let isComplete = await withTaskGroup(of: Bool.self) { group in
                    group.addTask {
                        await readChats([start.coupleChat].compactMap(\.self), pages: coupleChatPages, into: found)
                    }
                    group.addTask { await readOtherChats(start.otherChats, into: found) }
                    group.addTask { await readWholeChats(start.wholeChats, into: found) }
                    guard part == .everything else { return await group.allSatisfy(\.self) }
                    group.addTask { await readAnswers(seen: start.seenAnswers, into: found) }
                    group.addTask { await readTopics(start.topics, seen: start.seenAnswers, into: found) }
                    group.addTask { await readLetters(from: start.letters, into: found) }
                    group.addTask { await readStories(into: found) }
                    return await group.allSatisfy(\.self)
                }
                if !Task.isCancelled { await found.finish(isComplete: isComplete && part == .everything) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Each kind. True when all of it is as the server has it.

    /// The chats this phone has words from come first, with room for all of them. A message taken back in
    /// one of them must not wait behind chats that were never read here.
    private func readOtherChats(_ chats: [OlderHistoryStart.Chat], into found: Progress) async -> Bool {
        let known = await found.withWords(chats)
        let knownIDs = Set(known.map(\.threadID))
        guard await readChats(known, pages: known.count + otherChatPages, into: found) else { return false }
        return await readChats(chats.filter { !knownIDs.contains($0.threadID) }, pages: otherChatPages, into: found)
    }

    /// Nothing older is missing here, so only a change can matter, such as a message somebody took back. Each
    /// chat that changed since this phone last read it costs one request.
    private func readWholeChats(_ chats: [OlderHistoryStart.Chat], into found: Progress) async -> Bool {
        let changed = await found.changed(chats)
        guard !changed.isEmpty else { return true }
        let isComplete = await withTaskGroup(of: Bool.self) { group in
            for first in 0..<Self.wholeChatsAtOnce {
                group.addTask {
                    var isComplete = true
                    for chat in stride(from: first, to: changed.count, by: Self.wholeChatsAtOnce).map({ changed[$0] }) {
                        guard !Task.isCancelled else { return false }
                        do {
                            try await readAgain(chat)
                            await found.hasRead(chat)
                        } catch {
                            isComplete = false
                            // Without a connection the rest would fail too, each after its own wait.
                            if error is URLError { return false }
                        }
                    }
                    return isComplete
                }
            }
            return await group.allSatisfy(\.self)
        }
        await found.saveReadDates(for: chats)
        return isComplete
    }

    private func readChats(_ chats: [OlderHistoryStart.Chat], pages: Int, into found: Progress) async -> Bool {
        var pagesLeft = pages
        var isComplete = true
        for chat in chats {
            var copy = await found.chat(chat.threadID)
            if copy.isCurrent(at: chat.updatedAt) { continue }
            let before = copy
            let reachedStart = await compare(&copy, with: chat, pagesLeft: &pagesLeft, into: found)
            if copy != before { await found.save(copy) }
            guard reachedStart else { return false }
            if copy.hasUnreadable { isComplete = false }
        }
        return isComplete
    }

    /// Compares `copy` with the server, newest page first, and reads what it lacks. False when it
    /// stopped before the start of the chat.
    private func compare(
        _ copy: inout ArchivedChat, with chat: OlderHistoryStart.Chat, pagesLeft: inout Int, into found: Progress
    ) async -> Bool {
        var cursor: ThreadChatMessageCursor?
        // The last search stopped here. Between the messages that are new since and this, the copy has
        // been compared already.
        var resume = copy.stoppedAt
        var isInParts = false
        var hasUnsaved = false
        while true {
            guard let page = await page(of: chat, before: cursor, for: copy, pagesLeft: &pagesLeft) else { break }
            let oldest = copy.replace(before: cursor, with: page.names, missing: page.missing)
            let isNews = !page.names.messages.isEmpty || !page.missing.isEmpty
            if isNews {
                hasUnsaved = true
                await found.show(copy)
            }
            guard page.names.hasMore else {
                copy.finishComparing(at: isInParts ? nil : chat.updatedAt)
                return true
            }
            guard let oldest else { break }
            cursor = oldest
            if !isNews, let stopped = resume {
                resume = nil
                if stopped < oldest {
                    cursor = stopped
                    isInParts = true
                }
            }
            if hasUnsaved, pagesLeft.isMultiple(of: Self.pagesPerSave) {
                hasUnsaved = false
                copy.stopComparing(at: cursor)
                await found.save(copy)
            }
        }
        copy.stopComparing(at: cursor)
        return false
    }

    /// Asks for whole messages where the copy has none, and otherwise for their names first. Nil when no
    /// more pages may be read or the server did not answer.
    private func page(
        of chat: OlderHistoryStart.Chat, before cursor: ThreadChatMessageCursor?, for copy: ArchivedChat,
        pagesLeft: inout Int
    ) async -> (names: ThreadChatNamedPage, missing: [ThreadChatNamedMessage])? {
        guard pagesLeft > 0, !Task.isCancelled else { return nil }
        pagesLeft -= 1
        guard let page = try? await chats.loadNamedPage(
            threadID: chat.threadID, subject: chat.subject, before: cursor, isWhole: !copy.hasMessages(before: cursor)
        ) else { return nil }
        let ids = copy.missing(from: page)
        guard !ids.isEmpty else { return (page, []) }
        return try? await (page, chats.loadNamedMessages(ids, threadID: chat.threadID, subject: chat.subject))
    }

    private func readAnswers(seen: Set<UUID>, into found: Progress) async -> Bool {
        guard let questions = try? await daily.loadHistoryQuestions(), !Task.isCancelled,
              let answers = try? await daily.loadHistoryAnswerDetails() else { return false }
        await found.replace {
            $0.questions = questions
            $0.answers = answers.opened(in: questions, seen: seen)
        }
        return true
    }

    /// The history of daily questions leaves topics out. The overview counts a topic's answers, and the
    /// counts stay the same when one answer goes and another comes, so each topic is read every time.
    /// There are six at most.
    private func readTopics(
        _ topics: [RemoteTopicSummary]?, seen: Set<UUID>, into found: Progress
    ) async -> Bool {
        guard let topics else { return false }
        let keys = Set(topics.map(\.topicKey))
        await found.replace { $0.topics = $0.topics.filter { keys.contains($0.key) } }
        return await withTaskGroup(of: Bool.self) { group in
            for first in 0..<Self.topicsAtOnce {
                group.addTask {
                    var isComplete = true
                    for index in stride(from: first, to: topics.count, by: Self.topicsAtOnce) {
                        let key = topics[index].topicKey
                        guard !Task.isCancelled, let detail = try? await topic(key) else {
                            isComplete = false
                            continue
                        }
                        let read = ArchivedTopic(detail, seen: seen, readAt: .now)
                        await found.replace { $0.topics[key] = read }
                        if read.hasUnreadable { isComplete = false }
                    }
                    return isComplete
                }
            }
            return await group.allSatisfy(\.self)
        }
    }

    private func readLetters(from cursors: [MailboxTab: LetterCursor], into found: Progress) async -> Bool {
        var letters: [Letter] = []
        var isComplete = true
        for (tab, cursor) in cursors {
            var next: LetterCursor? = cursor
            for _ in 0..<Self.letterPages {
                guard let before = next else { break }
                guard !Task.isCancelled,
                      let page = try? await mail.olderLetters(in: tab, before: before, limit: Self.letterPage)
                else { return false }
                letters += page.letters
                next = page.nextBefore
            }
            if next != nil { isComplete = false }
        }
        await found.replace { [letters] in $0.letters = letters }
        return isComplete
    }

    private func readStories(into found: Progress) async -> Bool {
        var stories: [RemoteStoryChainHistoryItem] = []
        var before: Int?
        for _ in 0..<Self.storyPages {
            guard !Task.isCancelled, let page = try? await storyChain.loadStoryChainHistory(
                starredOnly: false, beforeStoryNumber: before, limit: Self.storyPage
            ) else { return false }
            stories += page.stories
            before = page.nextBeforeStoryNumber
            if before == nil { break }
        }
        // A finished story keeps its lines, so one read whole before is not read again.
        let titles = Dictionary(stories.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        await found.replace { [stories] rest in
            rest.storyChain = stories
            rest.wholeStories.removeAll { titles[$0.id] != ($0.title ?? "") }
        }
        let known = Set(await found.history.rest.wholeStories.map(\.id))
        let unread = stories.filter { !known.contains($0.id) }
        for story in unread.prefix(Self.wholeStories) {
            guard !Task.isCancelled, let whole = try? await storyChain.loadStory(id: story.id) else { return false }
            await found.replace { $0.wholeStories.append(whole) }
        }
        return before == nil && unread.count <= Self.wholeStories
    }
}

/// Puts what was read together with the archive and saves it, and hands on what there is at most every
/// other second, because each time Search indexes all of it again. A message taken back goes at once.
private actor Progress {
    private let start: OlderHistoryStart
    private let archive: HistoryArchive
    private let purgeCount: Int
    private let continuation: AsyncStream<OlderHistory>.Continuation?
    private var chats: [UUID: ArchivedChat] = [:]
    private var rest = HistoryArchive.Rest()
    /// How each whole chat was dated when this phone last read it, by thread.
    private var readDates: [UUID: Date] = [:]
    private var lastSent = ContinuousClock.now
    private var hasNews = false

    init(
        start: OlderHistoryStart, archive: HistoryArchive, purgeCount: Int,
        continuation: AsyncStream<OlderHistory>.Continuation? = nil
    ) async {
        self.start = start
        self.archive = archive
        self.purgeCount = purgeCount
        self.continuation = continuation
        rest = await archive.rest(of: start.owner)
        readDates = await archive.readDates(of: start.owner)
        // Before the phone knows its chats, an empty list says nothing about the archived ones.
        guard start.knowsChats else { return }
        chats = await archive.chats(Set(start.chats.map(\.threadID)), of: start.owner)
    }

    var history: OlderHistory {
        var history = OlderHistory(coupleID: start.owner.coupleID)
        for chat in start.chats {
            guard let saved = chats[chat.threadID] else { continue }
            history.messages[chat.subject.id] = saved.messages
            history.takenBackIDs.formUnion(saved.takenBackIDs)
        }
        history.rest = rest
        return history
    }

    func chat(_ threadID: UUID) -> ArchivedChat {
        chats[threadID] ?? ArchivedChat(threadID: threadID)
    }

    /// The chats this phone keeps readable words from, in its own copy or in the archive.
    func withWords(_ list: [OlderHistoryStart.Chat]) -> [OlderHistoryStart.Chat] {
        list.filter { $0.hasCopy || chats[$0.threadID]?.messages.isEmpty == false }
    }

    func changed(_ list: [OlderHistoryStart.Chat]) -> [OlderHistoryStart.Chat] {
        list.filter { readDates[$0.threadID] != $0.updatedAt }
    }

    func hasRead(_ chat: OlderHistoryStart.Chat) {
        readDates[chat.threadID] = chat.updatedAt
    }

    /// Keeps the dates of `list` only. Any other chat is read again before Search trusts the phone's copy.
    func saveReadDates(for list: [OlderHistoryStart.Chat]) async {
        let ids = Set(list.map(\.threadID))
        readDates = readDates.filter { ids.contains($0.key) }
        await archive.save(readDates, of: start.owner, unlessPurgedSince: purgeCount)
    }

    func show(_ chat: ArchivedChat) {
        let isTakenBack = !Set(chat.takenBackIDs).isSubset(of: chats[chat.threadID]?.takenBackIDs ?? [])
        chats[chat.threadID] = chat
        send(at: isTakenBack ? .zero : .seconds(2))
    }

    func save(_ chat: ArchivedChat) async {
        chats[chat.threadID] = chat
        hasNews = true
        await archive.save(chat, of: start.owner, unlessPurgedSince: purgeCount)
    }

    func replace(_ change: @Sendable (inout HistoryArchive.Rest) -> Void) async {
        let before = rest
        change(&rest)
        guard rest != before else { return }
        send(at: .seconds(2))
        await archive.save(rest, of: start.owner, unlessPurgedSince: purgeCount)
    }

    func finish(isComplete: Bool) {
        guard hasNews || isComplete else { return }
        var history = history
        history.isComplete = isComplete
        continuation?.yield(history)
    }

    private func send(at interval: Duration) {
        hasNews = true
        guard lastSent.duration(to: .now) > interval else { return }
        hasNews = false
        lastSent = .now
        continuation?.yield(history)
    }
}
