import Foundation
import Testing
@testable import PaeoniaApp

/// The chat cache keeps failed messages, seen answers and older pages on the phone.
struct ThreadChatCacheFilesTests {
    private let owner = UUID()
    private let thread = UUID()

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatCacheFiles-\(UUID().uuidString)", isDirectory: true)
    }

    private func message(_ question: UUID, _ body: String, at seconds: Double = 5) -> ThreadChatMessage {
        ThreadChatMessage(
            id: UUID(), threadID: thread, subjectID: question, senderUserID: UUID(), body: body,
            createdAt: Date(timeIntervalSince1970: seconds), clientOperationID: nil, delivery: .sent
        )
    }

    @Test func aFailedMessageIsFoundInAQuestionThatIsNotInMemory() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let question = UUID()
        let operation = UUID()
        let sending = ThreadChatMessage(
            id: operation, threadID: nil, subjectID: question, senderUserID: owner, body: "Hi",
            createdAt: Date(timeIntervalSince1970: 5), clientOperationID: operation, delivery: .sending
        )
        await FileThreadChatCache(directoryURL: directory).append(sending, ownerUserID: owner)
        let reopened = FileThreadChatCache(directoryURL: directory)

        await reopened.markFailed(ownerUserID: owner, clientOperationID: operation)

        let messages = await reopened.messages(ownerUserID: owner, subjectID: question)
        #expect(messages.count == 1)
        #expect(messages.first?.delivery == .failed)
        await reopened.discardFailed(ownerUserID: owner, clientOperationID: operation)
        #expect(await reopened.messages(ownerUserID: owner, subjectID: question).isEmpty)
    }

    @Test func aRemoteDeletionClearsAnUnopenedChatsPreview() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let removed = message(ThreadChatSubject.coupleChatID, "A private message")
        let summary = ThreadChatSummary(
            threadID: thread, coupleID: UUID(), subject: .couple,
            createdAt: removed.createdAt, updatedAt: removed.createdAt,
            lastMessageID: removed.id, lastMessageAt: removed.createdAt,
            lastMessageSenderUserID: removed.senderUserID, lastMessageBody: removed.body
        )
        let cache = FileThreadChatCache(directoryURL: directory)
        await cache.saveSummaries([summary], ownerUserID: owner)

        await cache.markDeletedInAnyChat(ownerUserID: owner, messageID: removed.id, at: .now)

        let saved = await FileThreadChatCache(directoryURL: directory).summaries(ownerUserID: owner)
        #expect(saved.map(\.threadID) == [thread])
        #expect(saved.first?.lastMessageID == nil)
        #expect(saved.first?.lastMessageBody == nil)
    }

    enum MessageBefore: CaseIterable { case none, inTheChat, onlyOnTheCard }

    /// The chat's card, Us, Search and Siri all read this summary, also when the app opens without a connection.
    @Test(arguments: MessageBefore.allCases)
    func aWaitingMessageTheUserTakesBackLeavesTheChatsPreview(before: MessageBefore) async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let chat = ThreadChatSubject.coupleChatID
        let earlier = message(chat, "From the partner")
        let shown = before == .onlyOnTheCard ? UUID() : earlier.id
        await cache.saveSummaries([ThreadChatSummary(
            threadID: thread, coupleID: UUID(), subject: .couple, createdAt: earlier.createdAt,
            updatedAt: earlier.createdAt, lastMessageID: before == .none ? nil : shown,
            lastMessageAt: before == .none ? nil : Date(timeIntervalSince1970: before == .onlyOnTheCard ? 7 : 5),
            lastMessageSenderUserID: before == .none ? nil : UUID(),
            lastMessageBody: before == .none ? nil : "On the card", hasUnread: before == .onlyOnTheCard
        )], ownerUserID: owner)
        if before != .none { await cache.saveMessages([earlier], ownerUserID: owner, subjectID: chat) }
        let (first, second) = (waiting("Taken back first", at: 9), waiting("Taken back last", at: 10))
        await cache.append(first, ownerUserID: owner)
        await cache.append(second, ownerUserID: owner)
        #expect(await cache.summaries(ownerUserID: owner).first?.lastMessageBody == "Taken back last")

        await cache.takeBackUnsent(ownerUserID: owner, subjectID: chat, clientOperationID: second.id)
        #expect(await cache.summaries(ownerUserID: owner).first?.lastMessageBody == "Taken back first")
        await cache.takeBackUnsent(ownerUserID: owner, subjectID: chat, clientOperationID: first.id)

        let saved = await FileThreadChatCache(directoryURL: directory).summaries(ownerUserID: owner)
        #expect(saved.map(\.threadID) == [thread])
        #expect(saved.first?.lastMessageID == (before == .none ? nil : shown))
        let body: String? = switch before {
        case .none: nil
        case .inTheChat: "From the partner"
        case .onlyOnTheCard: "On the card"
        }
        #expect(saved.first?.lastMessageBody == body)
        let isUnread = saved.first?.isUnread(
            by: owner, readThrough: .init(createdAt: earlier.createdAt, messageID: earlier.id)
        )
        #expect(isUnread == (before == .onlyOnTheCard))
    }

    /// The server can show a waiting message on the card before its answer reaches this phone.
    @Test func aTakenBackMessageDoesNotReturnFromBehindTheNextOne() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let chat = ThreadChatSubject.coupleChatID
        func card(_ message: ThreadChatMessage, opened: Bool) -> ThreadChatSummary {
            ThreadChatSummary(
                threadID: thread, coupleID: UUID(), subject: .couple, createdAt: message.createdAt,
                updatedAt: message.createdAt, lastMessageID: message.id, lastMessageAt: message.createdAt,
                lastMessageSenderUserID: owner, lastMessageBody: message.body, lastMessageOpened: opened
            )
        }
        var opened = waiting("Opened by the partner", at: 5)
        opened.delivery = .sent
        await cache.saveSummaries([card(opened, opened: true)], ownerUserID: owner)
        await cache.saveMessages([opened], ownerUserID: owner, subjectID: chat)
        let (first, second) = (waiting("Taken back first", at: 9), waiting("Taken back last", at: 10))

        await cache.append(second, ownerUserID: owner)
        await cache.takeBackUnsent(ownerUserID: owner, subjectID: chat, clientOperationID: second.id)
        #expect(await cache.summaries(ownerUserID: owner).first?.lastMessageOpened == true)

        await cache.append(first, ownerUserID: owner)
        await cache.saveSummaries([card(first, opened: false)], ownerUserID: owner)
        await cache.append(second, ownerUserID: owner)
        await cache.takeBackUnsent(ownerUserID: owner, subjectID: chat, clientOperationID: first.id)
        await cache.takeBackUnsent(ownerUserID: owner, subjectID: chat, clientOperationID: second.id)
        #expect(await cache.summaries(ownerUserID: owner).first?.lastMessageBody == "Opened by the partner")
    }

    /// The server took the message, and it was edited or opened before this phone heard. Its own copy is on the card.
    @Test func theServersCopyStaysOnTheCardWhenTheWaitingOneGoes() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let sent = waiting("Before the edit", at: 9)
        await cache.append(sent, ownerUserID: owner)
        await cache.saveSummaries([ThreadChatSummary(
            threadID: thread, coupleID: UUID(), subject: .couple, createdAt: sent.createdAt, updatedAt: sent.createdAt,
            lastMessageID: sent.id, lastMessageAt: sent.createdAt, lastMessageSenderUserID: owner,
            lastMessageBody: "After the edit"
        )], ownerUserID: owner)

        await cache.discardUnsent(
            ownerUserID: owner, subjectID: ThreadChatSubject.coupleChatID, clientOperationID: sent.id
        )

        #expect(await cache.messages(ownerUserID: owner, subjectID: ThreadChatSubject.coupleChatID).isEmpty)
        #expect(await cache.summaries(ownerUserID: owner).first?.lastMessageBody == "After the edit")
    }

    private func waiting(_ body: String, at seconds: TimeInterval) -> ThreadChatMessage {
        let id = UUID()
        return ThreadChatMessage(
            id: id, threadID: thread, subjectID: ThreadChatSubject.coupleChatID, senderUserID: owner, body: body,
            createdAt: Date(timeIntervalSince1970: seconds), clientOperationID: id, delivery: .sending
        )
    }

    @Test func seenPartnerAnswersKeepOnlyTheNewestOnes() async {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileThreadChatCache(directoryURL: directory)
        let limit = ThreadChatCoreDocument.seenAnswerLimit
        let ids = (0..<(limit + 3)).map { _ in UUID() }

        for id in ids { await cache.markPartnerAnswerSeen(ownerUserID: owner, instanceID: id) }

        let seen = await cache.seenPartnerAnswers(ownerUserID: owner)
        #expect(seen.count == limit)
        #expect(!seen.contains(ids[0]))
        #expect(seen.contains(ids[3]))
        #expect(seen.contains(ids[limit + 2]))
    }

    @Test func olderMessagesJoinTheConfirmedOnesAndAPurgeStopsThem() async {
        let cache = InMemoryThreadChatCache()
        let question = UUID()
        let newest = message(question, "Newest", at: 20)
        let older = message(question, "Older", at: 10)
        let oldest = message(question, "Oldest", at: 1)
        await cache.saveMessages([newest, older], ownerUserID: owner, subjectID: question)
        let generation = await cache.purgeGeneration()

        #expect(await cache.mergeOlderMessages(
            [oldest], ownerUserID: owner, subjectID: question, unlessPurgedSince: generation
        ))
        let merged = await cache.messages(ownerUserID: owner, subjectID: question)
        #expect(merged.map(\.body) == ["Oldest", "Older", "Newest"])

        await cache.clearAll()
        #expect(await !cache.mergeOlderMessages(
            [oldest], ownerUserID: owner, subjectID: question, unlessPurgedSince: generation
        ))
        #expect(await cache.messages(ownerUserID: owner, subjectID: question).isEmpty)
    }
}

/// The chat opens on the newest page and loads older pages when the person scrolls up.
@MainActor
struct ThreadChatMessagePagingTests {
    private let owner = UUID()
    private let thread = UUID()

    private func makeDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatCacheFiles-\(UUID().uuidString)", isDirectory: true)
    }

    private func page(
        _ messages: [ThreadChatMessage],
        hasMore: Bool,
        oldestAt: Date? = nil
    ) -> ThreadChatMessagePage {
        ThreadChatMessagePage(
            messages: messages, hasMore: hasMore, oldestAt: oldestAt ?? messages.first?.createdAt
        )
    }

    @Test func aPageThatSkipsPastTheCacheReplacesItSoNoHoleRemains() {
        let fixture = ChatTestFixture()
        let old = fixture.partnerMessage(body: "Old", at: 1)
        let latest = fixture.partnerMessage(body: "Latest", at: 100)
        let result = ThreadChatMessage.keepingOlderCached(
            page([latest], hasMore: true), remote: [latest], cached: [old]
        )

        #expect(result.map(\.body) == ["Latest"])
    }

    @Test func aPageThatReachesTheStartReplacesTheCachedMessages() {
        let fixture = ChatTestFixture()
        let removed = fixture.partnerMessage(body: "Removed", at: 1)
        let kept = fixture.partnerMessage(body: "Kept", at: 10)
        let result = ThreadChatMessage.keepingOlderCached(
            page([kept], hasMore: false), remote: [kept], cached: [removed, kept]
        )

        #expect(result.map(\.body) == ["Kept"])
    }

    @Test func aRefreshKeepsOlderMessagesLoadedBefore() async throws {
        let fixture = ChatTestFixture()
        let service = fixture.makeService()
        let old = fixture.partnerMessage(body: "Old", at: 1)
        let current = fixture.partnerMessage(body: "Current", at: 10)
        await fixture.cache.saveMessages(
            [old, current], ownerUserID: fixture.ownerUserID, subjectID: fixture.question.questionID
        )
        await fixture.gateway.setRemote(summaries: [fixture.summary], messages: [current])
        await fixture.gateway.setPageHasMore(true)

        let result = try await service.refreshMessages(
            ownerUserID: fixture.ownerUserID, subjectID: fixture.question.questionID, threadID: fixture.threadID
        )

        #expect(result.map(\.body) == ["Old", "Current"])
    }

    @Test func aLiveResultKeepsOlderMessagesLoadedBefore() async {
        let fixture = ChatTestFixture()
        let service = fixture.makeService()
        let old = fixture.partnerMessage(body: "Old", at: 1)
        let current = fixture.partnerMessage(body: "Current", at: 10)
        let arrived = fixture.partnerMessage(body: "Arrived", at: 11)
        await fixture.cache.saveMessages(
            [old, current], ownerUserID: fixture.ownerUserID, subjectID: fixture.question.questionID
        )
        let updates = service.liveMessageUpdates(
            ownerUserID: fixture.ownerUserID, subjectID: fixture.question.questionID, threadID: fixture.threadID
        )
        var iterator = updates.makeAsyncIterator()

        await fixture.gateway.liveSource.push(page([current, arrived], hasMore: true))
        await iterator.next()

        #expect(await fixture.cachedMessages().map(\.body) == ["Old", "Current", "Arrived"])
    }

    @Test func loadingOlderMessagesAsksForThePageBeforeTheOldestOnThePhone() async throws {
        let fixture = ChatTestFixture()
        let service = fixture.makeService()
        let oldest = fixture.partnerMessage(body: "Oldest cached", at: 10)
        let newest = fixture.partnerMessage(body: "Newest", at: 20)
        let earlier = fixture.partnerMessage(body: "Earlier", at: 5)
        await fixture.cache.saveMessages(
            [newest, oldest], ownerUserID: fixture.ownerUserID, subjectID: fixture.question.questionID
        )
        await fixture.gateway.setOlderPages([page([earlier], hasMore: true)])

        let hasMore = try await service.loadOlderMessages(
            ownerUserID: fixture.ownerUserID, subjectID: fixture.question.questionID, threadID: fixture.threadID
        )

        #expect(hasMore)
        let cursor = ThreadChatMessageCursor(createdAt: oldest.createdAt, messageID: oldest.id)
        #expect(await fixture.gateway.loadCursors == [cursor])
        #expect(await fixture.cachedMessages().map(\.body) == ["Earlier", "Oldest cached", "Newest"])
    }

    @Test func readingBackToAMessageKeepsEveryPageUpToItOrNone() async throws {
        let fixture = ChatTestFixture()
        let service = fixture.makeService()
        let owner = fixture.ownerUserID, subject = fixture.question.questionID
        let wanted = fixture.partnerMessage(body: "Wanted", at: 5)
        let between = fixture.partnerMessage(body: "Between", at: 10)
        await fixture.cache.saveMessages(
            [fixture.partnerMessage(body: "Newest", at: 20)], ownerUserID: owner, subjectID: subject
        )
        func readBack() async throws -> Bool {
            try await service.loadOlderMessages(
                ownerUserID: owner, subjectID: subject, threadID: fixture.threadID, through: wanted.id
            )
        }

        // The second page fails, so the first is not kept with a hole after it.
        await fixture.gateway.setOlderPages([page([between], hasMore: true)], thenFails: true)
        await #expect(throws: (any Error).self) { try await readBack() }
        #expect(await fixture.cachedMessages().map(\.body) == ["Newest"])

        let tooFar = fixture.partnerMessage(body: "Too far", at: 1)
        await fixture.gateway.setOlderPages([
            page([between], hasMore: true), page([wanted], hasMore: true), page([tooFar], hasMore: false),
        ])
        #expect(try await readBack())
        #expect(await fixture.cachedMessages().map(\.body) == ["Wanted", "Between", "Newest"])
    }

    @Test func theLastPageEndsTheList() async throws {
        let fixture = ChatTestFixture()
        let service = fixture.makeService()
        await fixture.cache.saveMessages(
            [fixture.partnerMessage(body: "Only", at: 10)],
            ownerUserID: fixture.ownerUserID,
            subjectID: fixture.question.questionID
        )
        await fixture.gateway.setOlderPages([page([fixture.partnerMessage(body: "First", at: 1)], hasMore: false)])

        let hasMore = try await service.loadOlderMessages(
            ownerUserID: fixture.ownerUserID, subjectID: fixture.question.questionID, threadID: fixture.threadID
        )

        #expect(!hasMore)
        #expect(await fixture.cachedMessages().count == 2)
    }

    /// A server page of "Just us" with a call the person declined with a reply, and the partner's
    /// ask to talk, as `threads:get_thread_messages` sends it to the person called.
    private func justUsPage(
        _ fixture: ChatTestFixture, callID: UUID, replyID: UUID, askID: UUID
    ) throws -> ThreadChatMessagePage {
        let (thread, partner, owner) = (fixture.threadID, fixture.partnerUserID, fixture.ownerUserID)
        func row(_ id: UUID, sender: UUID, at time: String, body: String? = nil, call: String = "null",
                 talk: String = "null") -> String {
            """
            {"thread_id":"\(thread)","message_id":"\(id)","sender_user_id":"\(sender)",\
            "body":\(body.map { "\"\($0)\"" } ?? "null"),"created_at":"\(time)","edited_at":null,\
            "deleted_at":null,"moderation_status":"visible","media":[],"media_asset_ids":[],"reactions":[],\
            "reply_to_message_id":null,"reply_to_answer_id":null,"reply_to_game_result_source":null,\
            "call":\(call),"talk":\(talk)}
            """
        }
        let rows = [
            row(callID, sender: partner, at: "2026-11-22T04:28:53.301Z",
                call: #"{"outcome":"missed","duration_seconds":null,"end":"declined","is_video":false,"asleep":false}"#
            ),
            row(replyID, sender: owner, at: "2026-11-22T04:28:53.417Z", body: "Jeg ringer deg om 10 min"),
            row(askID, sender: partner, at: "2026-11-22T04:33:30.398Z",
                talk: #"{"state":"asked","expires_at":"2026-11-22T06:33:30.398Z","answer":null,"planned_for":null}"#),
        ]
        let json = #"{"has_more":false,"messages":["# + rows.joined(separator: ",") + "]}"
        return try PaeoniaConvexClient.decoder.decode(ThreadMessagesPageRow.self, from: Data(json.utf8))
            .page(subjectID: ThreadChatSubject.coupleChatID)
    }

    @Test func aDeclinedCallAndAnAskToTalkKeepWhatTheyAreThroughTheOutboxMergeAndTheFile() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = ChatTestFixture()
        let owner = fixture.ownerUserID
        let callID = UUID()
        let askID = UUID()
        // The reply waits in the outbox, with its sending copy in the chat, as `queueDeclineReply` leaves it.
        let operation = fixture.operationProvider.makeOperation()
        let payload = DeclineCallReplyPayload(callID: callID, coupleID: UUID(), body: "Jeg ringer deg om 10 min")
        try await fixture.pendingStore.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: operation, operationKind: .declineCallWithReply,
            idempotencyScope: "thread-chat", requestData: try JSONEncoder().encode(payload)))
        let cache = FileThreadChatCache(directoryURL: directory)
        await cache.append(payload.sendingCopy(operation: operation, senderUserID: owner), ownerUserID: owner)
        let service = ThreadChatService(
            gateway: fixture.gateway, cache: cache, pendingOperationStore: fixture.pendingStore)
        let subjectID = ThreadChatSubject.coupleChatID
        var updates = service.liveMessageUpdates(ownerUserID: owner, subjectID: subjectID, threadID: fixture.threadID)
            .makeAsyncIterator()

        // The server names the reply by its outbox operation (`calls:decline_call`).
        let page = try justUsPage(fixture, callID: callID, replyID: operation.id, askID: askID)
        await fixture.gateway.liveSource.push(page)
        await updates.next()

        let reopened = await FileThreadChatCache(directoryURL: directory)
            .messages(ownerUserID: owner, subjectID: subjectID)
        let pending = await service.pendingMessages(
            ownerUserID: owner, coupleID: payload.coupleID, subjectID: subjectID)
        let shown = ThreadChatMessage.visibleOrdered(remote: reopened, optimistic: pending)
        try #require(shown.map(\.id) == [callID, operation.id, askID])
        #expect(shown[0].call?.end == .declined)
        #expect(shown[0].call?.wasDeclinedHere == true)
        #expect(shown[1].delivery == .sent)
        #expect(shown[1].clientOperationID == operation.id)
        #expect(shown[2].talk?.state == .asked)
    }

    @Test func anAskToTalkStaysTheChatsPreviewThroughTheFile() async throws {
        let directory = makeDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let couple = UUID()
        let json = """
            [{"thread_id":"\(thread)","couple_id":"\(couple)","kind":"couple","daily_question_id":null,\
            "memory_id":null,"story_id":null,"game_kind":null,"available":true,\
            "created_at":"2026-11-01T10:00:00.000Z","updated_at":"2026-11-22T04:33:30.398Z","deleted_at":null,\
            "moderation_status":"visible","last_message_id":"\(UUID())",\
            "last_message_at":"2026-11-22T04:33:30.398Z",\
            "last_message_sender_user_id":"\(UUID())","last_message_deleted_at":null,\
            "last_message_moderation_status":"visible","last_message_body":null,"last_message_media_type":null,\
            "last_message_call":null,\
            "last_message_talk":{"state":"asked","expires_at":"2026-11-22T06:33:30.398Z",\
            "answer":null,"planned_for":null},\
            "viewer_read_through_at":null,"viewer_read_through_message_id":null,"has_unread":true,\
            "topic_key":null,"private_topic":false}]
            """
        let rows = try PaeoniaConvexClient.decoder.decode([ConversationThreadRow].self, from: Data(json.utf8))
        let cache = FileThreadChatCache(directoryURL: directory)
        await cache.saveSummaryPage(
            ThreadSummaryPage(rows: rows), ownerUserID: owner, unlessPurgedSince: await cache.purgeGeneration())

        let saved = await FileThreadChatCache(directoryURL: directory).summaries(ownerUserID: owner)
        #expect(saved.first?.lastMessageTalk?.state == .asked)
        #expect(saved.first?.lastMessagePreview == saved.first?.lastMessageTalk?.preview)
    }
}
