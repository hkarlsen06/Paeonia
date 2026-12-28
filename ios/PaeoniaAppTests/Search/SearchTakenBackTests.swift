import Foundation
import Testing
@testable import PaeoniaApp

/// A message somebody took back while its chat was closed on this phone. Nobody opens the chat in these
/// tests, only Search. Every text here is synthetic.
@MainActor
struct SearchTakenBackTests {
    private let owner = UUID()
    private let couple = UUID()
    private let threadID = UUID()
    private let cache = InMemoryThreadChatCache()
    private let gateway: ChatTestGateway
    private let directory = FileManager.default.temporaryDirectory
        .appendingPathComponent("SearchTakenBackTests-\(UUID().uuidString)", isDirectory: true)

    init() {
        gateway = ChatTestGateway(threadID: threadID, messageID: UUID())
    }

    @Test func itLeavesSearchAndThePhoneAtTheNextSearch() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        var messages = ["Good morning", "Zephyrmark", "Good night"].enumerated()
            .map { message($1, in: .couple, at: $0) }
        await cache.saveMessages(messages, ownerUserID: owner, subjectID: ThreadChatSubject.coupleChatID)
        await setServer(messages, changedAt: 10)
        #expect(await search("zephyrmark").count == 1)
        // The first search after an update reads the chat once, and then not again until it changes.
        #expect(await search("zephyrmark").count == 1)
        #expect(await gateway.loadCallCount == 1)

        messages[1] = messages[1].takenBack
        await setServer(messages, changedAt: 11)
        await gateway.setFailure(true)
        #expect(await search("zephyrmark").count == 1)
        await gateway.setFailure(false)
        #expect(await search("zephyrmark").isEmpty)
        #expect(await search("good").count == 2)
        #expect(await gateway.loadCallCount == 3)
        // The chat's own copy lost the words too.
        let kept = await cache.messages(ownerUserID: owner, subjectID: ThreadChatSubject.coupleChatID)
        #expect(kept.map(\.body) == ["Good morning", "", "Good night"])
    }

    @Test func itLeavesAGamesChatToo() async {
        defer { try? FileManager.default.removeItem(at: directory) }
        let game = GameChatSubject(coupleID: couple, kind: .storyChain)
        let written = message("Zephyrmark", in: .game(game), at: 0)
        func timeline(_ message: ThreadChatMessage) -> GameChatTimeline {
            GameChatTimeline(threadID: threadID, messages: [message], results: [], hasMore: false)
        }
        _ = await cache.saveGameTimeline(
            timeline(written), ownerUserID: owner, subjectID: game.id, older: false,
            unlessPurgedSince: cache.purgeGeneration()
        )
        await cache.saveSummaries([summary(.game(game), last: written, changedAt: 10)], ownerUserID: owner)
        await gateway.setGameTimelinePages([timeline(written)])
        #expect(await search("zephyrmark").count == 1)

        await cache.saveSummaries([summary(.game(game), last: written.takenBack, changedAt: 11)], ownerUserID: owner)
        await gateway.setGameTimelinePages([timeline(written.takenBack)])
        #expect(await search("zephyrmark").isEmpty)
    }

    // MARK: - Fixtures

    /// Opens Search, types `text` and waits until everything was read, the way `MainTabView` does.
    private func search(_ text: String) async -> [SearchResult] {
        let archive = HistoryArchive(directoryURL: directory)
        let (loader, owner) = (loader, owner)
        let reader = OlderHistoryReader(
            chats: gateway, daily: RecordingDailyChallengeReadGateway(rows: []), mail: NoOlderLetters(),
            storyChain: UnavailableGamesGateway(), topic: { _ in throw URLError(.badURL) },
            readAgain: { try await loader.readAgain($0, ownerUserID: owner) }, archive: archive
        )
        let start = await loader.olderHistoryStart(ownerUserID: owner, coupleID: couple)
        var older = await OlderHistoryReader.archived(from: start, in: archive)
        for await history in reader.read(from: start, unlessPurgedSince: await archive.purgeCount()) { older = history }
        let content = await loader.load(
            ownerUserID: owner, coupleID: couple, memories: [], stories: [], older: older,
            locale: Locale(identifier: "en")
        )
        return SearchLibrary(content).search(SearchQuery(text)).all
    }

    private var loader: SearchLocalContentLoader {
        SearchLocalContentLoader(
            chatService: ThreadChatService(
                gateway: gateway, cache: cache, pendingOperationStore: InMemoryPendingSyncOperationRepository()
            ),
            snapshotCache: InMemoryDailyChallengeSnapshotCache(),
            topicsCache: FileTopicsCache(directoryURL: directory.appending(path: "topics")),
            storyChainCache: FileStoryChainCache.inMemory()
        )
    }

    /// The live feed brings the chat's new date to the phone, and the server has the messages.
    private func setServer(_ messages: [ThreadChatMessage], changedAt: TimeInterval) async {
        let changed = messages.last.map { summary(.couple, last: $0, changedAt: changedAt) }
        await cache.saveSummaries([changed].compactMap(\.self), ownerUserID: owner)
        await gateway.setRemote(summaries: [], messages: messages)
    }

    private func message(_ body: String, in subject: ThreadChatSubject, at second: Int) -> ThreadChatMessage {
        ThreadChatMessage(
            id: UUID(), threadID: threadID, subjectID: subject.id, senderUserID: UUID(), body: body,
            createdAt: Date(timeIntervalSince1970: Double(second)), clientOperationID: nil, delivery: .sent
        )
    }

    private func summary(
        _ subject: ThreadChatSubject, last: ThreadChatMessage, changedAt: TimeInterval
    ) -> ThreadChatSummary {
        ThreadChatSummary(
            threadID: threadID, coupleID: couple, subject: subject, createdAt: last.createdAt,
            updatedAt: Date(timeIntervalSince1970: changedAt), lastMessageID: last.id, lastMessageAt: last.createdAt,
            lastMessageSenderUserID: last.senderUserID, lastMessageBody: last.body
        )
    }
}

private struct NoOlderLetters: TestMailGateway {}
