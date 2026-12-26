#if os(iOS)
import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct ChatHistoryCacheTests {
    typealias Wire = ChatRecoveryTests
    typealias Row = Wire.Row

    @MainActor
    private struct Store {
        let fixture: Wire.Fixture
        let row: Row
        let cache: FileThreadChatCache
        let directory: URL
        var owner: UUID { fixture.pair.bob.id }
        var subject: UUID { fixture.subject }

        init() throws {
            fixture = try Wire.Fixture()
            row = try fixture.message("AmberMarigold", from: fixture.old)
            directory = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
            cache = FileThreadChatCache(directoryURL: directory)
        }

        func page(_ rows: [Row]) throws -> ThreadChatMessagePage {
            let data = try fixture.live(Wire.messages, ["messages": rows, "has_more": true] as Row)
            return try PaeoniaConvexClient.decoder.decode(ThreadMessagesPageRow.self, from: data)
                .page(subjectID: subject)
        }

        func preview() throws -> ThreadSummaryPage {
            var summary = try fixture.summary(row)
            summary["kind"] = "story"
            summary["story_id"] = subject.encryptionID
            summary["daily_question_id"] = nil
            let data = try fixture.live(Wire.summaries, [summary])
            return try ThreadSummaryPage(rows: PaeoniaConvexClient.decoder.decode(
                [ConversationThreadRow].self, from: data
            ))
        }

        func seed() async throws -> ThreadChatMessage {
            try fixture.install(shared: true)
            let page = try page([row])
            let readable = try #require(page.messages.first)
            let summary = try preview()
            let generation = await cache.purgeGeneration()
            #expect(await cache.saveSummaryPage(summary, ownerUserID: owner, unlessPurgedSince: generation))
            await cache.saveMessages(page.messages, ownerUserID: owner, subjectID: subject)
            try fixture.install()
            return readable
        }

        func load(cache other: FileThreadChatCache? = nil) async -> SearchLocalContent {
            let service = ThreadChatService(
                gateway: ChatTestGateway(threadID: fixture.thread, messageID: UUID()),
                cache: other ?? cache, pendingOperationStore: InMemoryPendingSyncOperationRepository()
            )
            let loader = SearchLocalContentLoader(
                chatService: service, snapshotCache: InMemoryDailyChallengeSnapshotCache(),
                topicsCache: FileTopicsCache(directoryURL: directory.appending(path: "topics")),
                storyChainCache: FileStoryChainCache.inMemory()
            )
            let story = Story(
                id: subject, authorUserID: fixture.pair.alice.id,
                mediaAssetID: UUID(), caption: "Weekend", createdAt: .now
            )
            return await loader.load(
                ownerUserID: owner, coupleID: fixture.pair.couple, names: SearchNames(), memories: [],
                stories: [story], locale: Locale(identifier: "en")
            )
        }
    }

    @Test func aSummaryEvictsOnlyItsMatchingMessageAndStopsAStaleFetch() async throws {
        let store = try Store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let cache = store.cache
        let visible = try await store.seed()
        let owner = store.owner
        let subject = store.subject
        let other = UUID()
        await cache.saveMessages([visible], ownerUserID: other, subjectID: subject)
        let query = SearchQuery("ambermarigold")
        #expect(SearchLibrary(await store.load()).search(query).all.first?.key == visible.id)
        let stale = await cache.beginFetch()
        let generation = await cache.purgeGeneration()
        let preview = try store.preview()
        #expect(await cache.saveSummaryPage(preview, ownerUserID: owner, unlessPurgedSince: generation))
        #expect(await !cache.mergeFetchedMessages([visible], ownerUserID: owner, subjectID: subject, ticket: stale))

        let fresh = FileThreadChatCache(directoryURL: store.directory)
        let messages = await fresh.messages(ownerUserID: owner, subjectID: subject)
        let hidden = try #require(messages.first)
        #expect(hidden.unreadable == true && hidden.body.isEmpty && !hidden.isDeleted)
        #expect(hidden.id == visible.id && hidden.createdAt == visible.createdAt)
        #expect(!hidden.canEdit(by: hidden.senderUserID, now: hidden.createdAt))
        #expect(hidden.displayBody == String(localized: .chatsMessageUnavailableHere))
        let summaries = await fresh.summaries(ownerUserID: owner)
        #expect(summaries.first?.lastMessageBody == nil && summaries.first?.lastMessagePreview == hidden.displayBody)
        #expect(await fresh.messages(ownerUserID: other, subjectID: subject) == [visible])
        let after = await store.load(cache: fresh)
        #expect(after.historyIsPartial && SearchLibrary(after).search(query).isEmpty)
    }

    @Test func liveHistoryReplacesOldSearchHitsAndRejectsAnEarlierContentRead() async throws {
        let store = try Store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        _ = try await store.seed()
        let cached = await store.load()
        let model = SearchViewModel()
        var holdsNextRead = false
        var release: CheckedContinuation<Void, Never>?
        let source = SearchViewModel.Source(load: { _ in
            guard holdsNextRead else { return await store.load() }
            holdsNextRead = false
            await withCheckedContinuation { release = $0 }
            return cached
        })
        let observer = Task { await model.observeContentChanges(ownerUserID: store.owner) }
        defer {
            observer.cancel()
            model.end()
        }
        await model.begin(query: "ambermarigold", source: source)
        try #require(await waitUntil { model.results.results(of: .message).count == 1 })

        holdsNextRead = true
        let stale = Task { await model.refreshContent() }
        defer { release?.resume() }
        try #require(await waitUntil { release != nil })
        try await sendMixedPage(to: store)
        try #require(await waitUntil { model.phase == .finished && model.results.isEmpty && model.historyIsPartial })
        release?.resume()
        release = nil
        await stale.value
        #expect(model.results.isEmpty && model.historyIsPartial)
        model.query = "NovemberPlum"
        #expect(await waitUntil { model.results.results(of: .message).count == 1 })
    }

    private func sendMixedPage(to store: Store) async throws {
        let new = try store.fixture.message("NovemberPlum", from: store.fixture.phone)
        let page = try store.page([store.row, new])
        try #require(page.messages.count == 2)
        #expect(page.hasMore && page.oldestAt == page.messages[0].createdAt)
        #expect(page.messages[0].unreadable == true && page.messages[1].body == "NovemberPlum")
        let cache = store.cache
        let generation = await cache.purgeGeneration()
        #expect(await cache.saveLiveMessages(
            page.messages, ownerUserID: store.owner, subjectID: store.subject, unlessPurgedSince: generation
        ))
        let summary = await cache.summaries(ownerUserID: store.owner).first
        #expect(summary?.lastMessageBody == nil && summary?.lastMessageUnreadable == true)
    }

    @Test func gamePagesAndConfirmedOperationsKeepOnlyThePlaceholderAcrossRestarts() async throws {
        let store = try Store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let original = try await store.seed()
        let cache = store.cache
        let generation = await cache.purgeGeneration()
        let owner = store.owner
        let subject = store.subject
        var page = GameChatTimeline(threadID: store.fixture.thread, messages: [original], results: [], hasMore: false)
        #expect(await cache.saveGameTimeline(
            page, ownerUserID: owner, subjectID: subject, older: false, unlessPurgedSince: generation
        ))
        let summary = try store.preview()
        #expect(await cache.saveSummaryPage(summary, ownerUserID: owner, unlessPurgedSince: generation))
        let restarted = FileThreadChatCache(directoryURL: store.directory)
        let loaded = await restarted.gameTimeline(ownerUserID: owner, subjectID: subject)
        let hidden = try #require(loaded?.messages.first)
        #expect(hidden.body.isEmpty && hidden.unreadable == true)
        let pending = ThreadChatMessage(
            id: original.id, threadID: original.threadID, subjectID: subject, senderUserID: original.senderUserID,
            body: original.body, createdAt: original.createdAt, clientOperationID: UUID(), delivery: .sending
        )
        let claimed = ThreadChatMessage.claimingPending(remote: [hidden], cached: [], pending: [pending])
        let merged = ThreadChatMessage.visibleOrdered(remote: claimed, optimistic: [pending])
        #expect(merged.first?.unreadable == true && merged.first?.clientOperationID == pending.clientOperationID)
        try store.fixture.install(shared: true)
        page.messages = try store.page([store.row]).messages
        #expect(await restarted.saveGameTimeline(
            page, ownerUserID: owner, subjectID: subject, older: false, unlessPurgedSince: generation
        ))
        #expect(await restarted.summaries(ownerUserID: owner).first?.lastMessageBody == original.body)
    }

    @Test func grantRewindsOnlyTheCursorAndArchiveLossAlsoProtectsColdFilesBeforeRefresh() async throws {
        let store = try Store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        let owner = store.owner
        let subject = store.subject
        let couple = store.fixture.pair.couple
        let old = try await store.seed()
        let operation = UUID()
        let unsent = ThreadChatMessage(
            id: operation, threadID: nil, subjectID: subject, senderUserID: owner,
            body: "Unsent work", createdAt: old.createdAt.addingTimeInterval(1),
            clientOperationID: operation, delivery: .sending
        )
        await store.cache.append(unsent, ownerUserID: owner)
        let through = ThreadChatMessageCursor(createdAt: old.createdAt, messageID: old.id)
        _ = await store.cache.markRead(ownerUserID: owner, threadID: store.fixture.thread, through: through)
        #expect(await store.cache.summaryCursor(ownerUserID: owner) != nil)
        try await store.cache.rewindAfterHistoryChange(owner: owner, couple: couple)
        #expect(await store.cache.summaryCursor(ownerUserID: owner) == nil)
        #expect(await store.cache.messages(ownerUserID: owner, subjectID: subject) == [old, unsent])

        let cold = FileThreadChatCache(directoryURL: store.directory)
        let generation = await cold.purgeGeneration()
        let fetch = await cold.beginFetch()
        try await cold.rewindAfterHistoryChange(owner: owner, couple: couple, historyChanged: true)
        #expect(await !cold.mergeFetchedMessages([old], ownerUserID: owner, subjectID: subject, ticket: fetch))
        #expect(await !cold.saveLiveMessages(
            [old], ownerUserID: owner, subjectID: subject, unlessPurgedSince: generation
        ))
        let restarted = FileThreadChatCache(directoryURL: store.directory)
        let saved = await restarted.messages(ownerUserID: owner, subjectID: subject)
        try #require(saved.count == 2)
        #expect(saved[0].id == old.id && saved[0].body.isEmpty && saved[0].unreadable == true)
        #expect(saved[1] == unsent)
        #expect(await restarted.readMarks(ownerUserID: owner)[store.fixture.thread] == through)
        #expect(await restarted.summaries(ownerUserID: owner).first?.lastMessageBody == nil)
    }

    @Test func aReadFailureCannotPretendThatOldContentWasCleared() async throws {
        let store = try Store()
        defer { try? FileManager.default.removeItem(at: store.directory) }
        _ = try await store.seed()
        let files = ThreadChatCacheFiles(directoryURL: store.directory)
        let path = files.subjectURL(store.owner, store.subject.uuidString)
        try FileManager.default.removeItem(at: path)
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: false)
        let cold = FileThreadChatCache(directoryURL: store.directory)
        await #expect(throws: (any Error).self) {
            try await cold.rewindAfterHistoryChange(
                owner: store.owner, couple: store.fixture.pair.couple, historyChanged: true
            )
        }
    }
}
#endif
