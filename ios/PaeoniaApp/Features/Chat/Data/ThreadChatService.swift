import Foundation

protocol ThreadChatServicing: ThreadChatViewOnceServicing {
    func cachedGameTimeline(ownerUserID: UUID, subject: GameChatSubject) async -> GameChatTimeline?
    func refreshGameTimeline(ownerUserID: UUID, subject: GameChatSubject) async throws
    func loadOlderGameTimeline(ownerUserID: UUID, subject: GameChatSubject) async throws
    nonisolated func liveGameTimelineUpdates(ownerUserID: UUID, subject: GameChatSubject) -> AsyncStream<Void>

    func keepGameResult(_ result: GameConversationResult, ownerUserID: UUID, source: GameConversationSource) async
    func cachedGameResult(ownerUserID: UUID, source: GameConversationSource) async -> GameConversationResult?
    func refreshGameResult(ownerUserID: UUID, coupleID: UUID, source: GameConversationSource) async throws
        -> GameConversationResult?
    nonisolated func liveGameResultUpdates(ownerUserID: UUID, coupleID: UUID, source: GameConversationSource)
        -> AsyncStream<Void>
    func cachedThreadSummaries(ownerUserID: UUID) async -> [ThreadChatSummary]
    func refreshThreadSummaries(ownerUserID: UUID) async throws -> [ThreadChatSummary]
    func cachedMessages(ownerUserID: UUID, subjectID: UUID) async -> [ThreadChatMessage]
    func refreshMessages(
        ownerUserID: UUID,
        subjectID: UUID,
        threadID: UUID
    ) async throws -> [ThreadChatMessage]
    /// Reads the newest page and merges it into the cache. Older cached messages stay as they were.
    @discardableResult
    func refreshNewestMessages(
        ownerUserID: UUID, subjectID: UUID, threadID: UUID
    ) async throws -> (page: ThreadChatMessagePage, purgeGeneration: Int)
    /// Loads the page of messages before the oldest one this phone has, and keeps it.
    /// Returns whether older messages remain.
    func loadOlderMessages(ownerUserID: UUID, subjectID: UUID, threadID: UUID) async throws -> Bool
    /// Loads and keeps every message between the oldest one this phone has and `messageID`.
    /// Returns whether older messages remain.
    func loadOlderMessages(
        ownerUserID: UUID, subjectID: UUID, threadID: UUID, through messageID: UUID
    ) async throws -> Bool
    /// The question's rounds as last saved on this phone, nil before the first read.
    func cachedRounds(ownerUserID: UUID, questionID: UUID) async -> DailyQuestionChatRoundsRow?
    /// Reads the question's rounds from the server and keeps them on this phone.
    func refreshRounds(ownerUserID: UUID, coupleID: UUID, questionID: UUID) async throws -> DailyQuestionChatRoundsRow?
    /// Follows the question's rounds while the caller iterates. Each result is saved on
    /// this phone before the stream yields, so the caller re-reads the saved copy.
    nonisolated func liveRoundUpdates(ownerUserID: UUID, coupleID: UUID, questionID: UUID) -> AsyncStream<Void>
    /// Follows one thread's messages while the caller iterates. Each result is
    /// merged into the chat cache before the stream yields, so the caller re-reads
    /// the cache. The stream ends when the caller's task is cancelled.
    nonisolated func liveMessageUpdates(ownerUserID: UUID, subjectID: UUID, threadID: UUID) -> AsyncStream<Void>
    /// When the user last saw each thread on this phone, keyed by thread id.
    func chatReadMarks(ownerUserID: UUID) async -> [UUID: ThreadChatMessageCursor]
    /// Records that the user has seen the thread up to `cursor`, and tells the
    /// unread badges to update when that moved the mark forward.
    func markThreadRead(ownerUserID: UUID, threadID: UUID, through cursor: ThreadChatMessageCursor) async
    /// Questions whose page the user has opened since the partner's answer showed up,
    /// on this phone.
    func seenPartnerAnswers(ownerUserID: UUID) async -> Set<UUID>
    /// Records that the user has seen the partner's answer, and tells the cards to
    /// update when that is new.
    func markPartnerAnswerSeen(ownerUserID: UUID, instanceID: UUID) async
    /// The daily question whose exchange the user hid on Us, on this phone.
    func hiddenExchange(ownerUserID: UUID) async -> UUID?
    /// Hides a daily question's exchange on Us. Nothing is sent.
    func hideExchange(ownerUserID: UUID, instanceID: UUID) async
    /// The daily question under which Us said that the words can be hidden, on this phone.
    func hidingTipExchange(ownerUserID: UUID) async -> UUID?
    func saveHidingTip(ownerUserID: UUID, instanceID: UUID) async
    /// The messages still sending in one couple's chat about a question. A message queued in an
    /// earlier relationship never shows in a later one.
    func pendingMessages(ownerUserID: UUID, coupleID: UUID, subjectID: UUID) async -> [ThreadChatMessage]
    func hasPendingThreadCreation(ownerUserID: UUID, coupleID: UUID, subjectID: UUID) async -> Bool
    /// Removes a message that failed to send, so the retry replaces it.
    func discardFailedMessage(ownerUserID: UUID, clientOperationID: UUID) async
    // swiftlint:disable:next function_parameter_count
    func queueMessage(
        ownerUserID: UUID,
        coupleID: UUID,
        subject: ThreadChatSubject,
        threadID: UUID?,
        body: String,
        attachments: ThreadChatAttachmentsPayload?,
        createThread: Bool,
        replyTo: ThreadChatItemID?,
        operation: SyncClientOperation
    ) async throws -> ThreadChatMessage
    /// Queues a voice message. The recording travels in the queued operation, so it
    /// still sends after the app closes or the phone goes offline.
    func queueVoiceMessage( // swiftlint:disable:this function_parameter_count
        ownerUserID: UUID,
        coupleID: UUID,
        subject: ThreadChatSubject,
        threadID: UUID?,
        voice: ThreadChatVoicePayload,
        createThread: Bool,
        replyTo: ThreadChatItemID?,
        operation: SyncClientOperation
    ) async throws -> ThreadChatMessage
    nonisolated var editIdentity: EncryptionIdentity? { get }
    /// Replaces the text of the user's own message. The live message query brings the
    /// change to both phones. Throws `ThreadChatEditWindowClosedError` once the
    /// server says the five minutes are over.
    func editMessage(_ request: EditThreadMessageRequest) async throws
    func canCancelSend(ownerUserID: UUID, operationID: UUID) async -> Bool
    func pendingDeletions(ownerUserID: UUID, subjectID: UUID?) async -> ThreadChatPendingDeletions
    /// Takes back the user's own message for both people. A message the server has is
    /// shown as deleted at once, and the delete waits in the send queue when the phone is
    /// offline. A message still sending or failed is dropped from this phone instead, and
    /// its send stops. Throws `ThreadChatServiceError.stillSending` for the first message of
    /// a chat while later messages wait for that chat.
    @discardableResult
    func deleteMessage(
        ownerUserID: UUID,
        message: ThreadChatMessage,
        operation: SyncClientOperation
    ) async throws -> ThreadChatDeletionResult
    /// The partner took a message back and this phone heard it in a silent push. The cached
    /// chat shows the message as deleted, with no text, and its files leave this phone.
    func applyRemoteDeletion(ownerUserID: UUID, messageID: UUID) async
    /// Sets the user's emoji reaction to a message or an answer, or takes it back with nil.
    /// The chat's live feeds bring the change to this phone, so a caller without them reads
    /// the chat again.
    func setReaction(on item: ThreadChatItemID, emoji: String?) async throws
    /// Tells the partner's phone this person is typing in the chat, or has stopped.
    func setTyping(coupleID: UUID, subject: ThreadChatSubject, isTyping: Bool) async
    /// Tells the partner's phone this person has the chat on screen, or has left it.
    func setChatOpen(coupleID: UUID, subject: ThreadChatSubject, isOpen: Bool) async
    /// Tells the server this person has read the thread up to `messageID`, for read receipts.
    @discardableResult
    func markThreadReadOnServer(threadID: UUID, messageID: UUID) async -> Bool
    /// Tells the server this person has seen the partner's answer, so it stops showing
    /// as new on their other devices and the partner sees it was read. Returns whether
    /// the server took it.
    @discardableResult
    func markPartnerAnswerSeenOnServer(instanceID: UUID) async -> Bool
    /// Follows the partner's typing and read state while the caller iterates.
    nonisolated func livePresence(coupleID: UUID, subject: ThreadChatSubject) -> AsyncStream<ThreadChatPresence>
}

extension ThreadChatServicing {
    func cachedGameTimeline(ownerUserID _: UUID, subject _: GameChatSubject) -> GameChatTimeline? { nil }
    func refreshGameTimeline(ownerUserID _: UUID, subject _: GameChatSubject) throws {
        throw ThreadChatServiceError.unavailable
    }
    func loadOlderGameTimeline(ownerUserID _: UUID, subject _: GameChatSubject) throws {}
    nonisolated func liveGameTimelineUpdates(ownerUserID _: UUID, subject _: GameChatSubject) -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }

    func keepGameResult(_: GameConversationResult, ownerUserID _: UUID, source _: GameConversationSource) {}
    func cachedGameResult(ownerUserID _: UUID, source _: GameConversationSource) -> GameConversationResult? { nil }
    func refreshGameResult(ownerUserID _: UUID, coupleID _: UUID, source _: GameConversationSource) throws
        -> GameConversationResult?
    {
        throw ThreadChatServiceError.unavailable
    }
    nonisolated func liveGameResultUpdates(ownerUserID _: UUID, coupleID _: UUID, source _: GameConversationSource)
        -> AsyncStream<Void>
    {
        AsyncStream { $0.finish() }
    }

    func loadOlderMessages(ownerUserID _: UUID, subjectID _: UUID, threadID _: UUID) -> Bool { false }
    func loadOlderMessages(
        ownerUserID: UUID, subjectID: UUID, threadID: UUID, through _: UUID
    ) async throws -> Bool {
        try await loadOlderMessages(ownerUserID: ownerUserID, subjectID: subjectID, threadID: threadID)
    }
    func cachedRounds(ownerUserID _: UUID, questionID _: UUID) -> DailyQuestionChatRoundsRow? { nil }
    func refreshRounds(
        ownerUserID _: UUID,
        coupleID _: UUID,
        questionID _: UUID
    ) throws -> DailyQuestionChatRoundsRow? { nil }
    nonisolated func liveRoundUpdates(ownerUserID _: UUID, coupleID _: UUID, questionID _: UUID) -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }

    nonisolated var editIdentity: EncryptionIdentity? { nil }
    func editMessage(_: EditThreadMessageRequest) throws {
        throw ThreadChatServiceError.unavailable
    }

    func applyRemoteDeletion(ownerUserID _: UUID, messageID _: UUID) {}

    func canCancelSend(ownerUserID _: UUID, operationID _: UUID) -> Bool { false }

    func pendingDeletions(ownerUserID _: UUID, subjectID _: UUID?) -> ThreadChatPendingDeletions {
        ThreadChatPendingDeletions()
    }

    func deleteMessage(
        ownerUserID _: UUID,
        message _: ThreadChatMessage,
        operation _: SyncClientOperation
    ) throws -> ThreadChatDeletionResult {
        throw ThreadChatServiceError.unavailable
    }

    func setReaction(on _: ThreadChatItemID, emoji _: String?) throws {
        throw ThreadChatServiceError.unavailable
    }

    func setTyping(coupleID _: UUID, subject _: ThreadChatSubject, isTyping _: Bool) {}
    func setChatOpen(coupleID _: UUID, subject _: ThreadChatSubject, isOpen _: Bool) {}
    @discardableResult
    func markThreadReadOnServer(threadID _: UUID, messageID _: UUID) -> Bool { true }
    @discardableResult
    func markPartnerAnswerSeenOnServer(instanceID _: UUID) -> Bool { true }
    nonisolated func livePresence(coupleID _: UUID, subject _: ThreadChatSubject) -> AsyncStream<ThreadChatPresence> {
        AsyncStream { $0.finish() }
    }

    // swiftlint:disable:next function_parameter_count
    func queueVoiceMessage(
        ownerUserID _: UUID,
        coupleID _: UUID,
        subject _: ThreadChatSubject,
        threadID _: UUID?,
        voice _: ThreadChatVoicePayload,
        createThread _: Bool,
        replyTo _: ThreadChatItemID?,
        operation _: SyncClientOperation
    ) throws -> ThreadChatMessage { throw ThreadChatServiceError.unavailable }

    func chatReadMarks(ownerUserID _: UUID) -> [UUID: ThreadChatMessageCursor] { [:] }
    func markThreadRead(ownerUserID _: UUID, threadID _: UUID, through _: ThreadChatMessageCursor) {}
    func seenPartnerAnswers(ownerUserID _: UUID) -> Set<UUID> { [] }
    func markPartnerAnswerSeen(ownerUserID _: UUID, instanceID _: UUID) {}
    func refreshNewestMessages(
        ownerUserID _: UUID, subjectID _: UUID, threadID _: UUID
    ) throws -> (page: ThreadChatMessagePage, purgeGeneration: Int) { throw ThreadChatServiceError.unavailable }
    func hiddenExchange(ownerUserID _: UUID) -> UUID? { nil }
    func hideExchange(ownerUserID _: UUID, instanceID _: UUID) {}
    func hidingTipExchange(ownerUserID _: UUID) -> UUID? { nil }
    func saveHidingTip(ownerUserID _: UUID, instanceID _: UUID) {}

    /// Services without a live connection (previews, scenarios) have nothing to follow.
    nonisolated func liveMessageUpdates(
        ownerUserID _: UUID,
        subjectID _: UUID,
        threadID _: UUID
    ) -> AsyncStream<Void> {
        AsyncStream { $0.finish() }
    }
}

actor ThreadChatService: ThreadChatServicing {
    let gateway: any ThreadChatGateway
    let cache: any ThreadChatCaching
    let pendingOperationStore: any PendingSyncOperationPersisting
    /// Removes the files of deleted attachments and voice messages from this phone.
    let mediaCache: (any MediaCacheEvicting)?
    let encoder = JSONEncoder()
    var gameTimelineVersions: [GameChatSubject: Int] = [:]

    init(
        gateway: any ThreadChatGateway,
        cache: any ThreadChatCaching,
        pendingOperationStore: any PendingSyncOperationPersisting,
        mediaCache: (any MediaCacheEvicting)? = nil
    ) {
        self.gateway = gateway
        self.cache = cache
        self.pendingOperationStore = pendingOperationStore
        self.mediaCache = mediaCache
    }

    func cachedThreadSummaries(ownerUserID: UUID) async -> [ThreadChatSummary] {
        await cache.summaries(ownerUserID: ownerUserID)
    }

    func refreshThreadSummaries(ownerUserID: UUID) async throws -> [ThreadChatSummary] {
        // Read before the request, so a purge that runs while it is in flight
        // makes the save a no-op.
        let generation = await cache.purgeGeneration()
        // Pages of the chats that changed after a little before the kept cursor (`LiveFeedOverlap`),
        // until one comes back empty.
        var cursor = await cache.summaryCursor(ownerUserID: ownerUserID)?.rereadingWindow
        while true {
            let page = try await gateway.loadThreadSummaryPage(after: cursor)
            await cache.saveSummaryPage(page, ownerUserID: ownerUserID, unlessPurgedSince: generation)
            guard await cache.purgeGeneration() == generation else { return [] }
            LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
            // A page that ends where it started would come back the same.
            guard let next = page.cursor, next != cursor else { break }
            cursor = next
        }
        return await cache.summaries(ownerUserID: ownerUserID)
    }

    func cachedMessages(ownerUserID: UUID, subjectID: UUID) async -> [ThreadChatMessage] {
        await cache.messages(ownerUserID: ownerUserID, subjectID: subjectID)
    }

    func refreshMessages(
        ownerUserID: UUID,
        subjectID: UUID,
        threadID: UUID
    ) async throws -> [ThreadChatMessage] {
        let newest = try await refreshNewestMessages(ownerUserID: ownerUserID, subjectID: subjectID, threadID: threadID)
        // Notify observers right after the newest page lands so new messages render and live
        // subscriptions attach without waiting behind up to 20 older-page revalidation fetches.
        LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
        await revalidateOlderCachedMessages(
            ownerUserID: ownerUserID,
            subjectID: subjectID,
            threadID: threadID,
            newestPage: newest.page,
            purgeGeneration: newest.purgeGeneration
        )
        return await cache.messages(ownerUserID: ownerUserID, subjectID: subjectID)
    }

    /// Reads the newest page and merges it into the cache. Older cached messages stay as
    /// they were, so a caller that opens the chat follows up with
    /// `revalidateOlderCachedMessages`.
    func refreshNewestMessages(
        ownerUserID: UUID,
        subjectID: UUID,
        threadID: UUID
    ) async throws -> (page: ThreadChatMessagePage, purgeGeneration: Int) {
        let generation = await cache.purgeGeneration()
        let ticket = await cache.beginFetch()
        let page = try await gateway.loadMessages(threadID: threadID, subjectID: subjectID, before: nil)
        let cached = await cache.messages(ownerUserID: ownerUserID, subjectID: subjectID)
        let pending = await loadPendingMessages(ownerUserID: ownerUserID, coupleID: nil, subjectID: subjectID)
        let remote = await withDeletions(
            ThreadChatMessage.claimingPending(remote: page.messages, cached: cached, pending: pending),
            cached: cached,
            ownerUserID: ownerUserID
        )
        await cache.mergeFetchedMessages(
            ThreadChatMessage.keepingOlderCached(page, remote: remote, cached: cached),
            ownerUserID: ownerUserID,
            subjectID: subjectID,
            ticket: ticket
        )
        return (page, generation)
    }

    func loadOlderMessages(ownerUserID: UUID, subjectID: UUID, threadID: UUID) async throws -> Bool {
        let generation = await cache.purgeGeneration()
        let cached = await cache.messages(ownerUserID: ownerUserID, subjectID: subjectID)
        guard let oldest = Self.oldestConfirmedCursor(in: cached) else { return false }
        let page = try await gateway.loadMessages(
            threadID: threadID,
            subjectID: subjectID,
            before: oldest
        )
        await cache.mergeOlderMessages(
            await withDeletions(page.messages, cached: cached, ownerUserID: ownerUserID),
            ownerUserID: ownerUserID,
            subjectID: subjectID,
            unlessPurgedSince: generation
        )
        // A page of only removed messages would repeat the same request, so it ends the list.
        return page.hasMore && !page.messages.isEmpty
    }

    func cachedRounds(ownerUserID: UUID, questionID: UUID) async -> DailyQuestionChatRoundsRow? {
        await cache.rounds(ownerUserID: ownerUserID, subjectID: questionID)
    }

    func refreshRounds(
        ownerUserID: UUID,
        coupleID: UUID,
        questionID: UUID
    ) async throws -> DailyQuestionChatRoundsRow? {
        let ticket = await cache.beginFetch()
        let rounds = try await gateway.loadRounds(coupleID: coupleID, questionID: questionID)
        await cache.saveFetchedRounds(rounds, ownerUserID: ownerUserID, subjectID: questionID, ticket: ticket)
        return rounds
    }

    nonisolated func liveRoundUpdates(ownerUserID: UUID, coupleID: UUID, questionID: UUID) -> AsyncStream<Void> {
        let gateway = gateway
        return following({ gateway.liveRounds(coupleID: coupleID, questionID: questionID) }) { rounds, generation in
            await self.cache.saveLiveRounds(
                rounds,
                ownerUserID: ownerUserID,
                subjectID: questionID,
                unlessPurgedSince: generation
            )
        }
    }

    nonisolated func liveMessageUpdates(
        ownerUserID: UUID,
        subjectID: UUID,
        threadID: UUID
    ) -> AsyncStream<Void> {
        let gateway = gateway
        return following({ gateway.liveMessages(threadID: threadID, subjectID: subjectID) }) { page, generation in
            await self.saveLiveMessages(
                page,
                ownerUserID: ownerUserID,
                subjectID: subjectID,
                purgeGeneration: generation
            )
        }
    }

    private func saveLiveMessages(
        _ page: ThreadChatMessagePage,
        ownerUserID: UUID,
        subjectID: UUID,
        purgeGeneration: Int
    ) async -> Bool {
        let cached = await cache.messages(ownerUserID: ownerUserID, subjectID: subjectID)
        let pending = await loadPendingMessages(ownerUserID: ownerUserID, coupleID: nil, subjectID: subjectID)
        let remote = await withDeletions(
            ThreadChatMessage.claimingPending(remote: page.messages, cached: cached, pending: pending),
            cached: cached,
            ownerUserID: ownerUserID
        )
        // The screen's task is cancelled on sign-out and account switch, but nothing
        // waits for this writer. Stop here, and let the cache refuse the save if a
        // purge ran since the subscription started.
        guard !Task.isCancelled else { return false }
        return await cache.saveLiveMessages(
            ThreadChatMessage.keepingOlderCached(page, remote: remote, cached: cached),
            ownerUserID: ownerUserID,
            subjectID: subjectID,
            unlessPurgedSince: purgeGeneration
        )
    }

    func discardFailedMessage(ownerUserID: UUID, clientOperationID: UUID) async {
        await cache.discardFailed(ownerUserID: ownerUserID, clientOperationID: clientOperationID)
    }

    func chatReadMarks(ownerUserID: UUID) async -> [UUID: ThreadChatMessageCursor] {
        await cache.readMarks(ownerUserID: ownerUserID)
    }

    nonisolated var editIdentity: EncryptionIdentity? { gateway.editIdentity }

    // An edit is not queued. It only makes sense within minutes of sending, so a
    // failure leaves the text in the message box for the person to try again.
    func editMessage(_ request: EditThreadMessageRequest) async throws {
        do {
            try await gateway.editMessage(request)
        } catch {
            if String(describing: error).contains("messages can only be edited for 5 minutes") {
                throw ThreadChatEditWindowClosedError()
            }
            throw error
        }
    }

    // A reaction is not queued either. A failure puts the earlier reaction back on screen
    // and says so, and the live queries bring the change to both phones.
    func setReaction(on item: ThreadChatItemID, emoji: String?) async throws {
        try await gateway.setReaction(on: item, emoji: emoji)
    }

    // Typing and read receipts are live hints, so a failed call is dropped rather than
    // queued. The next keystroke or the next message tries again.
    func setTyping(coupleID: UUID, subject: ThreadChatSubject, isTyping: Bool) async {
        try? await gateway.setTyping(coupleID: coupleID, subject: subject, isTyping: isTyping)
    }

    func setChatOpen(coupleID: UUID, subject: ThreadChatSubject, isOpen: Bool) async {
        try? await gateway.setChatOpen(coupleID: coupleID, subject: subject, isOpen: isOpen)
    }

    @discardableResult
    func markThreadReadOnServer(threadID: UUID, messageID: UUID) async -> Bool {
        (try? await gateway.markThreadRead(threadID: threadID, messageID: messageID)) != nil
    }

    @discardableResult
    func markPartnerAnswerSeenOnServer(instanceID: UUID) async -> Bool {
        (try? await gateway.markAnswerSeen(instanceID: instanceID)) != nil
    }

    nonisolated func livePresence(coupleID: UUID, subject: ThreadChatSubject) -> AsyncStream<ThreadChatPresence> {
        gateway.livePresence(coupleID: coupleID, subject: subject)
    }

    func markThreadRead(ownerUserID: UUID, threadID: UUID, through cursor: ThreadChatMessageCursor) async {
        guard await cache.markRead(ownerUserID: ownerUserID, threadID: threadID, through: cursor) else { return }
        LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
    }

    func seenPartnerAnswers(ownerUserID: UUID) async -> Set<UUID> {
        await cache.seenPartnerAnswers(ownerUserID: ownerUserID)
    }

    func markPartnerAnswerSeen(ownerUserID: UUID, instanceID: UUID) async {
        guard await cache.markPartnerAnswerSeen(ownerUserID: ownerUserID, instanceID: instanceID) else { return }
        LocalStoreChanges.post(.threadChat, ownerUserID: ownerUserID)
    }

    func hiddenExchange(ownerUserID: UUID) async -> UUID? {
        await cache.hiddenExchange(ownerUserID: ownerUserID)
    }

    func hideExchange(ownerUserID: UUID, instanceID: UUID) async {
        await cache.hideExchange(ownerUserID: ownerUserID, instanceID: instanceID)
    }

    func hidingTipExchange(ownerUserID: UUID) async -> UUID? {
        await cache.hidingTipExchange(ownerUserID: ownerUserID)
    }

    func saveHidingTip(ownerUserID: UUID, instanceID: UUID) async {
        await cache.saveHidingTip(ownerUserID: ownerUserID, instanceID: instanceID)
    }
}

/// The server refused an edit because the message is older than five minutes.
nonisolated struct ThreadChatEditWindowClosedError: Error, Equatable, Sendable {}

nonisolated enum ThreadChatServiceError: Error, Equatable, Sendable {
    case unavailable
    /// The first message of a chat, while later messages wait for that chat. It can be taken
    /// back once the chat exists.
    case stillSending
    case missingResponse
}
