import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct ThreadChatLiveTests {
    @Test func partnerMessageAppearsWhileTheChatIsOpenAndIsCached() async {
        let fixture = ChatTestFixture()
        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        let viewModel = fixture.makeViewModel()
        let observing = Task { await viewModel.observeLiveUpdates() }

        await fixture.gateway.liveSource.push([fixture.partnerMessage(body: "Thinking of you")])

        let appeared = await waitUntil { viewModel.messages.map(\.body) == ["Thinking of you"] }
        #expect(appeared)
        // Offline reopen reads the cache, so the message must be stored there.
        let cached = await fixture.cachedMessages()
        #expect(cached.map(\.body) == ["Thinking of you"])
        observing.cancel()
        await observing.value
    }

    /// VoiceOver announces a message that comes in while the chat is open, but not the ones
    /// the chat already had, or an older one that turns up late.
    @Test func onlyANewPartnerMessageInTheOpenChatIsAnnounced() async {
        let fixture = ChatTestFixture()
        let source = fixture.gateway.liveSource
        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        let morning = fixture.partnerMessage(body: "Good morning", at: 1)
        let evening = fixture.partnerMessage(body: "See you tonight", at: 10)
        await fixture.gateway.setRemote(summaries: [fixture.summary], messages: [morning])
        let viewModel = fixture.makeViewModel()
        viewModel.setScreenActive(true)
        await viewModel.load()
        #expect(viewModel.messages.map(\.body) == ["Good morning"])
        #expect(viewModel.arrivedMessage == nil)

        let observing = Task { await viewModel.observeLiveUpdates() }
        await source.push([morning, evening])
        #expect(await waitUntil { viewModel.arrivedMessage?.body == "See you tonight" })

        await source.push([morning, fixture.partnerMessage(body: "Written offline", at: 5), evening])
        #expect(await waitUntil { viewModel.messages.count == 3 })
        #expect(viewModel.arrivedMessage?.body == "See you tonight")

        // App Lock covers a chat without taking it out of the view hierarchy.
        viewModel.setScreenActive(false)
        let covered = fixture.partnerMessage(body: "Behind the lock", at: 11)
        await source.push([morning, evening, covered])
        #expect(await waitUntil { viewModel.messages.last?.id == covered.id })
        viewModel.setScreenActive(true)
        #expect(viewModel.arrivedMessage?.id == evening.id)
        observing.cancel()
        await observing.value
    }

    @Test func serverCopyOfAStillSendingMessageDoesNotDuplicateIt() async throws {
        let fixture = ChatTestFixture()
        let source = fixture.gateway.liveSource
        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        let viewModel = fixture.makeViewModel()
        let observing = Task { await viewModel.observeLiveUpdates() }
        #expect(await waitUntil { source.subscriptionCount.value == 1 })

        #expect(await viewModel.send("On my way"))
        #expect(await waitUntil { viewModel.messages.map(\.delivery) == [.sending] })

        // The server copy arrives before the send's own response confirms it.
        let serverCopy = fixture.ownServerCopy(body: "On my way", at: 3)
        await fixture.gateway.liveSource.push([serverCopy])
        let settled = await waitUntil { viewModel.messages.map(\.id) == [fixture.messageID] }
        #expect(settled)
        #expect(viewModel.messages.first?.delivery == .sent)

        // The confirmation that follows keeps a single message.
        let sends = try await fixture.queuedOperations(.sendThreadMessage)
        let operation = try #require(sends.first)
        await fixture.confirm(operation.operation, body: "On my way")
        LocalStoreChanges.post(.threadChat, ownerUserID: fixture.ownerUserID)
        try await Task.sleep(for: .milliseconds(50))
        #expect(viewModel.messages.map(\.id) == [fixture.messageID])
        observing.cancel()
        await observing.value
    }

    @Test func aStillSendingMessageStaysVisibleWhenOtherMessagesArrive() async {
        let fixture = ChatTestFixture()
        let source = fixture.gateway.liveSource
        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        let viewModel = fixture.makeViewModel()
        let observing = Task { await viewModel.observeLiveUpdates() }
        #expect(await waitUntil { source.subscriptionCount.value == 1 })
        _ = await viewModel.send("Not sent yet")

        await fixture.gateway.liveSource.push([fixture.partnerMessage(body: "Hello")])

        let both = await waitUntil { viewModel.messages.map(\.body).sorted() == ["Hello", "Not sent yet"] }
        #expect(both)
        #expect(viewModel.messages.first(where: { $0.body == "Not sent yet" })?.delivery == .sending)
        observing.cancel()
        await observing.value
    }

    /// The app ends a protected subscription when its keys change, such as when this phone
    /// learns of another device of the partner. A message from that device that reaches the
    /// server afterwards still shows in the open chat, in its place by date.
    @Test func aMessageAfterTheSubscriptionEndsStillAppearsInTheOpenChat() async {
        let fixture = ChatTestFixture()
        let source = fixture.gateway.liveSource
        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        let viewModel = fixture.makeViewModel()
        let observing = Task { await viewModel.observeLiveUpdates() }
        let morning = fixture.partnerMessage(body: "Good morning", at: 1)
        let evening = fixture.partnerMessage(body: "See you tonight", at: 10)
        await source.push([morning, evening])
        #expect(await waitUntil { viewModel.messages.map(\.body) == ["Good morning", "See you tonight"] })

        source.end()
        await source.push([morning, fixture.partnerMessage(body: "Written offline", at: 5), evening])

        let appeared = await waitUntil {
            viewModel.messages.map(\.body) == ["Good morning", "Written offline", "See you tonight"]
        }
        #expect(appeared)
        #expect(source.subscriptionCount.value == 2)
        observing.cancel()
        await observing.value
    }

    @Test func aThreadThePartnerStartsOpensTheMessageSubscription() async {
        let fixture = ChatTestFixture()
        let source = fixture.gateway.liveSource
        let viewModel = fixture.makeViewModel()
        let observing = Task { await viewModel.observeLiveUpdates() }
        try? await Task.sleep(for: .milliseconds(30))
        #expect(source.subscriptionCount.value == 0)

        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        LocalStoreChanges.post(.threadChat, ownerUserID: fixture.ownerUserID)
        #expect(await waitUntil { source.subscriptionCount.value == 1 })

        await fixture.gateway.liveSource.push([fixture.partnerMessage(body: "Hi")])
        #expect(await waitUntil { viewModel.messages.map(\.body) == ["Hi"] })
        observing.cancel()
        await observing.value
    }

    private func takeBack(_ message: ThreadChatMessage, in fixture: ChatTestFixture) async throws {
        try await fixture.makeService().deleteMessage(
            ownerUserID: fixture.ownerUserID, message: message, operation: fixture.operationProvider.makeOperation()
        )
    }

    /// A message that this person took back stays out of the list until the server has the deletion.
    @Test(arguments: [false, true]) func summaryFeedWritesTheChatCache(isTakenBack: Bool) async throws {
        let fixture = ChatTestFixture()
        let cache = fixture.cache
        if isTakenBack { try await takeBack(fixture.ownServerCopy(body: "Miss you", at: 5), in: fixture) }
        let transport = PushTransport()
        let keys = LivePageKeys(
            owner: fixture.ownerUserID, partner: fixture.partnerUserID, couple: fixture.question.coupleID
        )
        let session = SyncSession(userID: fixture.ownerUserID, activeCoupleID: fixture.question.coupleID)
        let feed = ThreadChatLiveFeed(cache: cache, pendingOperationStore: fixture.pendingStore)
        let live = LiveQueryService(transport: transport, encryption: keys.reader)
        let task = Task { await feed.run(session: session, live: live) }
        defer { task.cancel() }

        let revision = fixture.messageID.encryptionID
        let (sealed, auth) = try fixture.signedPreview(keys.writer)
        // A plaintext preview and a valid preview attached to a different message must both
        // be discarded before the cache or cursor sees either thread.
        await transport.push(fixture.liveSummaryPage(
            thread: UUID(), message: fixture.messageID, body: "Unprotected", revision: revision
        ))
        await transport.push(fixture.liveSummaryPage(
            thread: UUID(), message: UUID(), body: sealed, revision: revision, auth: auth
        ))
        let valid = fixture.liveSummaryPage(
            thread: fixture.threadID, message: fixture.messageID, body: sealed, revision: revision, auth: auth
        )
        #expect(!valid.contains("Miss you"))
        await transport.push(valid)

        let owner = fixture.ownerUserID
        let stored = await waitUntil { await cache.summaries(ownerUserID: owner).count == 1 }
        #expect(stored)
        let summaries = await cache.summaries(ownerUserID: owner)
        #expect(summaries.map(\.threadID) == [fixture.threadID])
        #expect(summaries.first?.lastMessageBody == (isTakenBack ? nil : "Miss you"))
        #expect(summaries.first?.lastMessageID == (isTakenBack ? nil : fixture.messageID))
        // After a page with chats, the feed subscribes again from its last chat.
        #expect(Set(transport.openedPaths.value) == ["threads:get_conversation_threads"])
        #expect(await cache.summaryCursor(ownerUserID: owner)?.threadID == fixture.threadID)
        task.cancel()
        await task.value
    }

    @Test func aSecondLiveResultBeforeTheSendResponseDoesNotShowTheMessageTwice() async throws {
        let fixture = ChatTestFixture()
        let source = fixture.gateway.liveSource
        await fixture.cache.saveSummaries([fixture.summary], ownerUserID: fixture.ownerUserID)
        let viewModel = fixture.makeViewModel()
        let observing = Task { await viewModel.observeLiveUpdates() }
        #expect(await waitUntil { source.subscriptionCount.value == 1 })
        #expect(await viewModel.send("On my way"))

        let serverCopy = fixture.ownServerCopy(body: "On my way", at: 3)
        await source.push([serverCopy])
        #expect(await waitUntil { viewModel.messages.map(\.id) == [fixture.messageID] })

        // The next live result arrives before the send's own response. It carries the
        // same server copy, still without an operation id.
        await source.push([serverCopy, fixture.partnerMessage(body: "Hello", at: 6)])
        #expect(await waitUntil { viewModel.messages.count >= 2 })
        try await Task.sleep(for: .milliseconds(50))

        #expect(viewModel.messages.map(\.body) == ["On my way", "Hello"])
        let isStillSending = viewModel.messages.contains { $0.delivery == .sending }
        #expect(!isStillSending)
        observing.cancel()
        await observing.value
    }
}

private extension ChatTestFixture {
    func signedPreview(_ writer: PaeoniaEncryption) throws -> (String, String) {
        let revision = messageID.encryptionID
        var arguments: [String: Any] = [
            "p_thread_id": threadID.encryptionID, "p_client_operation_id": revision, "p_body": "Miss you",
        ]
        try ChatProtection.protect(path: "threads:send_thread_message", arguments: &arguments, encryption: writer)
        let sealed = try #require(arguments["p_body"] as? String)
        let proof = try ChatPlacementFixture.projection(
            #require(arguments["p_message_auth"] as? String), route: "thread:" + threadID.encryptionID,
            wire: sealed
        )
        let auth = try #require(String(data: JSONEncoder().encode(proof), encoding: .utf8))
        return (sealed, auth)
    }

    func liveSummaryPage(thread: UUID, message: UUID, body: String, revision: String, auth: String = "null") -> String {
        """
        [{"thread_id":"\(thread.uuidString)","couple_id":"\(question.coupleID.uuidString)",
        "kind":"daily_question","daily_question_id":"\(question.questionID.uuidString)",
        "created_at":"2026-05-01T10:00:00.000Z","updated_at":"2026-05-01T10:00:05.000Z","deleted_at":null,
        "moderation_status":"visible","last_message_id":"\(message.uuidString)",
        "last_message_at":"2026-05-01T10:00:05.000Z",
        "last_message_sender_user_id":"\(partnerUserID.uuidString)",
        "last_message_deleted_at":null,"last_message_moderation_status":"visible","last_message_body":"\(body)",
        "last_message_body_revision":"\(revision)","last_message_auth":\(auth),
        "has_unread":true,"available":true}]
        """
    }
}
