import Foundation

/// What the couple shared that only the server still has: the pages this phone's own copies stop
/// before. Search reads it and keeps it in memory while it is open. Nothing here is written to disk.
nonisolated struct OlderHistory: Sendable {
    let coupleID: UUID?
    /// By the chat's subject, in no particular order.
    fileprivate(set) var messages: [UUID: [ThreadChatMessage]] = [:]
    fileprivate(set) var questions: [DailyQuestionRow] = []
    fileprivate(set) var answers: [DailyAnswerDetailRow] = []
    fileprivate(set) var letters: [Letter] = []
    fileprivate(set) var storyChain: [RemoteStoryChainHistoryItem] = []
    fileprivate(set) var wholeStories: [RemoteStoryChainStory] = []
    /// Every page there is was read.
    fileprivate(set) var isComplete = false

    static let none = OlderHistory(coupleID: nil)

    init(coupleID: UUID?, messages: [UUID: [ThreadChatMessage]] = [:], isComplete: Bool = false) {
        self.coupleID = coupleID
        self.messages = messages
        self.isComplete = isComplete
    }
}

/// Where this phone's own copies end.
nonisolated struct OlderHistoryStart: Sendable {
    struct Chat: Sendable {
        enum Position: Sendable {
            /// Before this message, or from the newest one.
            case message(ThreadChatMessageCursor?)
            /// The same in a game's chat, whose pages hold results too.
            case game(GameChatSubject, GameChatTimelineCursor?)
        }

        let threadID: UUID
        let subjectID: UUID
        let position: Position
    }

    let coupleID: UUID
    /// The couple chat, which holds the most.
    var coupleChat: Chat?
    /// The others, newest first.
    var otherChats: [Chat] = []
    var letters: [MailboxTab: LetterCursor] = [:]
}

/// Reads older history from the server, page by page. It is told where to start and nothing else, so
/// no request it makes can hold what somebody searches for.
nonisolated struct OlderHistoryReader: Sendable {
    let chats: any ThreadChatGateway
    let daily: any DailyChallengeGateway
    let mail: any MailGateway
    let storyChain: any StoryChainGateway

    /// The server's largest page of messages (`MAX_MESSAGE_PAGE`).
    private static let messagePage = 100
    /// Enough for thousands of messages, and a bound on what one search costs.
    private static let coupleChatPages = 50
    private static let otherChatPages = 30
    private static let letterPage = 25
    private static let letterPages = 8
    private static let storyPage = 20
    private static let storyPages = 5
    /// Stories read whole, one request each. The rest have their title and first line.
    private static let wholeStories = 20

    /// Nil when the app has no server to ask, as in a developer scenario.
    static func live() -> OlderHistoryReader? {
        guard let client = try? PaeoniaConvexClientProvider.shared.client(), let mail = try? LiveMailGateway.live()
        else { return nil }
        return OlderHistoryReader(
            chats: LiveThreadChatGateway(client: client), daily: LiveDailyChallengeGateway(client: client),
            mail: mail, storyChain: LiveGamesGateway(client: client)
        )
    }

    /// What has been read so far, now and then while it reads and once at the end. Reading stops when
    /// the caller stops listening.
    func read(from start: OlderHistoryStart) -> AsyncStream<OlderHistory> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task(priority: .userInitiated) {
                let found = Collector(coupleID: start.coupleID, continuation: continuation)
                let isComplete = await withTaskGroup(of: Bool.self) { group in
                    group.addTask {
                        await readChats([start.coupleChat].compactMap(\.self), pages: Self.coupleChatPages, into: found)
                    }
                    group.addTask { await readChats(start.otherChats, pages: Self.otherChatPages, into: found) }
                    group.addTask { await readAnswers(into: found) }
                    group.addTask { await readLetters(from: start.letters, into: found) }
                    group.addTask { await readStories(into: found) }
                    return await group.allSatisfy(\.self)
                }
                if !Task.isCancelled { await found.finish(isComplete: isComplete) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: - Each kind. True when it was read to its end.

    private func readChats(_ chats: [OlderHistoryStart.Chat], pages: Int, into found: Collector) async -> Bool {
        var pagesLeft = pages
        for chat in chats {
            var position: OlderHistoryStart.Chat.Position? = chat.position
            while let from = position {
                guard pagesLeft > 0, !Task.isCancelled else { return false }
                pagesLeft -= 1
                guard let page = try? await page(of: chat, from: from) else { return false }
                await found.add { $0.messages[chat.subjectID, default: []] += page.messages }
                position = page.next
            }
        }
        return true
    }

    private func page(
        of chat: OlderHistoryStart.Chat, from position: OlderHistoryStart.Chat.Position
    ) async throws -> (messages: [ThreadChatMessage], next: OlderHistoryStart.Chat.Position?) {
        switch position {
        case let .message(before):
            let page = try await chats.loadMessages(
                threadID: chat.threadID, subjectID: chat.subjectID, before: before, limit: Self.messagePage
            )
            // A page of only removed messages would repeat the same request, so it ends the chat.
            let oldest = page.messages.map { ThreadChatMessageCursor(createdAt: $0.createdAt, messageID: $0.id) }.min()
            return (page.messages, page.hasMore ? oldest.map { .message($0) } : nil)
        case let .game(game, before):
            let page = try await chats.loadGameTimeline(subject: game, before: before)
            return (page.messages, page.hasMore ? page.nextBefore.map { .game(game, $0) } : nil)
        }
    }

    private func readAnswers(into found: Collector) async -> Bool {
        guard let questions = try? await daily.loadHistoryQuestions(), !Task.isCancelled,
              let answers = try? await daily.loadHistoryAnswerDetails() else { return false }
        await found.add {
            $0.questions = questions
            $0.answers = answers
        }
        return true
    }

    private func readLetters(from cursors: [MailboxTab: LetterCursor], into found: Collector) async -> Bool {
        for (tab, cursor) in cursors {
            var next: LetterCursor? = cursor
            for _ in 0..<Self.letterPages {
                guard let before = next, !Task.isCancelled else { break }
                guard let page = try? await mail.olderLetters(in: tab, before: before, limit: Self.letterPage)
                else { return false }
                await found.add { $0.letters += page.letters }
                next = page.nextBefore
            }
            if next != nil { return false }
        }
        return true
    }

    private func readStories(into found: Collector) async -> Bool {
        var stories: [RemoteStoryChainHistoryItem] = []
        var before: Int?
        for _ in 0..<Self.storyPages {
            guard !Task.isCancelled, let page = try? await storyChain.loadStoryChainHistory(
                starredOnly: false, beforeStoryNumber: before, limit: Self.storyPage
            ) else { return false }
            stories += page.stories
            await found.add { $0.storyChain += page.stories }
            before = page.nextBeforeStoryNumber
            if before == nil { break }
        }
        for story in stories.prefix(Self.wholeStories) {
            guard !Task.isCancelled, let whole = try? await storyChain.loadStory(id: story.id) else { return false }
            await found.add { $0.wholeStories.append(whole) }
        }
        return before == nil && stories.count <= Self.wholeStories
    }
}

/// Puts the pages together, and hands on what there is at most every other second, because each time
/// Search indexes all of it again.
private actor Collector {
    private var history: OlderHistory
    private let continuation: AsyncStream<OlderHistory>.Continuation
    private var lastSent = ContinuousClock.now
    private var hasNews = false

    init(coupleID: UUID, continuation: AsyncStream<OlderHistory>.Continuation) {
        history = OlderHistory(coupleID: coupleID)
        self.continuation = continuation
    }

    func add(_ change: @Sendable (inout OlderHistory) -> Void) {
        change(&history)
        hasNews = true
        guard lastSent.duration(to: .now) > .seconds(2) else { return }
        send()
    }

    func finish(isComplete: Bool) {
        history.isComplete = isComplete
        send()
    }

    private func send() {
        guard hasNews || history.isComplete else { return }
        hasNews = false
        lastSent = .now
        continuation.yield(history)
    }
}
