import Foundation

protocol ThreadChatGateway: Actor {
    func loadGameTimeline(subject: GameChatSubject, before: GameChatTimelineCursor?) async throws -> GameChatTimeline
    nonisolated func liveGameTimeline(subject: GameChatSubject) -> AsyncStream<GameChatTimeline>

    func loadGameResult(coupleID: UUID, source: GameConversationSource) async throws -> GameConversationResult?
    nonisolated func liveGameResults(coupleID: UUID, source: GameConversationSource)
        -> AsyncStream<GameConversationResult?>
    /// The chats that changed after `cursor`, one bounded page.
    func loadThreadSummaryPage(after cursor: ThreadSummaryCursor?) async throws -> ThreadSummaryPage
    /// The newest page of the thread, or the page before `before`.
    func loadMessages(
        threadID: UUID,
        subjectID: UUID,
        before: ThreadChatMessageCursor?
    ) async throws -> ThreadChatMessagePage
    /// The same with another page size, at most the server's 100.
    func loadMessages(
        threadID: UUID, subjectID: UUID, before: ThreadChatMessageCursor?, limit: Int
    ) async throws -> ThreadChatMessagePage
    /// The names of the messages before `before`, for a reader that keeps its own copy of the chat,
    /// with the messages themselves when `isWhole`. At most the server's 100.
    func loadNamedPage(
        threadID: UUID, subject: ThreadChatSubject, before: ThreadChatMessageCursor?, isWhole: Bool
    ) async throws -> ThreadChatNamedPage
    /// These messages, at most 100. One the server no longer has is left out.
    func loadNamedMessages(
        _ ids: [UUID], threadID: UUID, subject: ThreadChatSubject
    ) async throws -> [ThreadChatNamedMessage]
    func loadRounds(coupleID: UUID, questionID: UUID) async throws -> DailyQuestionChatRoundsRow
    /// Every result of the question's rounds query, newest state only.
    nonisolated func liveRounds(coupleID: UUID, questionID: UUID) -> AsyncStream<DailyQuestionChatRoundsRow>
    /// Every result of the thread's newest page query, newest state only.
    nonisolated func liveMessages(threadID: UUID, subjectID: UUID) -> AsyncStream<ThreadChatMessagePage>
    func createThreadWithMessage(
        _ payload: CreateChatThreadPayload,
        mediaAssetIDs: [UUID],
        operation: SyncClientOperation
    ) async throws -> ThreadChatMessageResponse
    func sendMessage(
        threadID: UUID,
        payload: SendChatMessagePayload,
        mediaAssetIDs: [UUID],
        operation: SyncClientOperation
    ) async throws -> ThreadChatMessageResponse
    /// Whether the couple has a subscription, as the server sees it now. What this phone last heard about it can be
    /// minutes old.
    func hasAccess(coupleID: UUID) async throws -> Bool
    /// Opens, keeps or reports a screenshot of a view-once message. Doing it again is fine,
    /// so a retry from the send queue is safe.
    func actOnViewOnceMessage(
        messageID: UUID,
        action: ThreadChatViewOnceAction,
        operation: SyncClientOperation
    ) async throws
    nonisolated var editIdentity: EncryptionIdentity? { get }
    func editMessage(_ request: EditThreadMessageRequest) async throws
    /// Takes back the user's own message for both phones. Deleting one that is already
    /// gone is fine, so a retry from the send queue is safe.
    func deleteMessage(messageID: UUID, operation: SyncClientOperation) async throws
    /// Sets the user's reaction to a message or an answer, or takes it back with nil.
    func setReaction(on item: ThreadChatItemID, emoji: String?) async throws
    func setTyping(coupleID: UUID, subject: ThreadChatSubject, isTyping: Bool) async throws
    func setChatOpen(coupleID: UUID, subject: ThreadChatSubject, isOpen: Bool) async throws
    func markThreadRead(threadID: UUID, messageID: UUID) async throws
    func markAnswerSeen(instanceID: UUID) async throws
    nonisolated func livePresence(coupleID: UUID, subject: ThreadChatSubject) -> AsyncStream<ThreadChatPresence>
}

extension ThreadChatGateway {
    /// Gateways with no server behind them have no subscription that ends.
    func hasAccess(coupleID _: UUID) throws -> Bool { true }

    /// Gateways with no server behind them have one page size.
    func loadMessages(
        threadID: UUID, subjectID: UUID, before: ThreadChatMessageCursor?, limit _: Int
    ) async throws -> ThreadChatMessagePage {
        try await loadMessages(threadID: threadID, subjectID: subjectID, before: before)
    }

    func loadNamedPage(
        threadID _: UUID, subject _: ThreadChatSubject, before _: ThreadChatMessageCursor?, isWhole _: Bool
    ) throws -> ThreadChatNamedPage {
        throw ThreadChatServiceError.unavailable
    }

    func loadNamedMessages(
        _: [UUID], threadID _: UUID, subject _: ThreadChatSubject
    ) throws -> [ThreadChatNamedMessage] {
        throw ThreadChatServiceError.unavailable
    }

    func loadGameTimeline(subject _: GameChatSubject, before _: GameChatTimelineCursor?) throws -> GameChatTimeline {
        throw ThreadChatServiceError.unavailable
    }
    nonisolated func liveGameTimeline(subject _: GameChatSubject) -> AsyncStream<GameChatTimeline> {
        AsyncStream { $0.finish() }
    }

    func loadGameResult(coupleID _: UUID, source _: GameConversationSource) throws -> GameConversationResult? {
        throw ThreadChatServiceError.unavailable
    }

    nonisolated func liveGameResults(coupleID _: UUID, source _: GameConversationSource)
        -> AsyncStream<GameConversationResult?>
    {
        AsyncStream { $0.finish() }
    }

    func loadRounds(coupleID _: UUID, questionID _: UUID) throws -> DailyQuestionChatRoundsRow {
        throw ThreadChatServiceError.unavailable
    }

    nonisolated func liveRounds(coupleID _: UUID, questionID _: UUID) -> AsyncStream<DailyQuestionChatRoundsRow> {
        AsyncStream { $0.finish() }
    }

    nonisolated var editIdentity: EncryptionIdentity? { nil }
    func editMessage(_: EditThreadMessageRequest) throws {
        throw ThreadChatServiceError.unavailable
    }

    func actOnViewOnceMessage(
        messageID _: UUID,
        action _: ThreadChatViewOnceAction,
        operation _: SyncClientOperation
    ) throws {
        throw ThreadChatServiceError.unavailable
    }

    func deleteMessage(messageID _: UUID, operation _: SyncClientOperation) throws {
        throw ThreadChatServiceError.unavailable
    }

    func setReaction(on _: ThreadChatItemID, emoji _: String?) throws {
        throw ThreadChatServiceError.unavailable
    }

    nonisolated func liveMessages(threadID _: UUID, subjectID _: UUID) -> AsyncStream<ThreadChatMessagePage> {
        AsyncStream { $0.finish() }
    }

    func setTyping(coupleID _: UUID, subject _: ThreadChatSubject, isTyping _: Bool) throws {}
    func setChatOpen(coupleID _: UUID, subject _: ThreadChatSubject, isOpen _: Bool) throws {}
    func markThreadRead(threadID _: UUID, messageID _: UUID) throws {}
    func markAnswerSeen(instanceID _: UUID) throws {}
    nonisolated func livePresence(coupleID _: UUID, subject _: ThreadChatSubject) -> AsyncStream<ThreadChatPresence> {
        AsyncStream { $0.finish() }
    }
}

actor LiveThreadChatGateway: ThreadChatGateway {
    let client: PaeoniaConvexClient
    private let isSignedIn: PaeoniaSignedInCheck

    init(client: PaeoniaConvexClient, isSignedIn: @escaping PaeoniaSignedInCheck = PaeoniaSignedIn.live) {
        self.client = client
        self.isSignedIn = isSignedIn
    }

    func hasAccess(coupleID: UUID) async throws -> Bool {
        let couple = try await LiveAccessGateway(client: client).loadAccessSnapshot().coupleEntitlement
        guard let couple, couple.coupleID == coupleID, couple.isEntitled else { return false }
        // The server may repeat an answer that is some seconds old.
        return couple.accessEndsAt.map { $0 > Date() } ?? true
    }

    func loadGameResult(coupleID: UUID, source: GameConversationSource) async throws -> GameConversationResult? {
        try await client.query(
            "gameConversations:get_game_conversation", args: GameConversationRequest(coupleID: coupleID, source: source)
        )
    }

    nonisolated func liveGameResults(coupleID: UUID, source: GameConversationSource)
        -> AsyncStream<GameConversationResult?>
    {
        ScreenLiveUpdates.values(
            "gameConversations:get_game_conversation",
            args: ["p_couple_id": coupleID.uuidString.lowercased(), "p_source": source],
            as: GameConversationResult?.self
        ) { $0 }
    }

    func loadThreadSummaryPage(after cursor: ThreadSummaryCursor?) async throws -> ThreadSummaryPage {
        let rows: [ConversationThreadRow] = try await client.query(
            "threads:get_conversation_threads",
            args: ThreadSummaryCursor.arguments(after: cursor)
        )
        return ThreadSummaryPage(rows: rows)
    }

    func loadMessages(
        threadID: UUID,
        subjectID: UUID,
        before: ThreadChatMessageCursor?
    ) async throws -> ThreadChatMessagePage {
        var request = ThreadMessagesRequest(threadID: threadID, before: before)
        request.sharesResultWithLiveChat = before == nil
        let row: ThreadMessagesPageRow
        do {
            row = try await client.query("threads:get_thread_messages", args: request)
        } catch where request.sharesResultWithLiveChat
            && (error.isRefusalOfChatWindow || error.isUnexplainedServerError) {
            request.sharesResultWithLiveChat = false
            row = try await client.query("threads:get_thread_messages", args: request)
        }
        return try row.checkedPage(threadID: threadID, subjectID: subjectID)
    }

    func loadMessages(
        threadID: UUID, subjectID: UUID, before: ThreadChatMessageCursor?, limit: Int
    ) async throws -> ThreadChatMessagePage {
        let request = ThreadMessagesRequest(threadID: threadID, limit: limit, before: before)
        let row: ThreadMessagesPageRow = try await client.query("threads:get_thread_messages", args: request)
        return try row.checkedPage(threadID: threadID, subjectID: subjectID)
    }

    func loadRounds(coupleID: UUID, questionID: UUID) async throws -> DailyQuestionChatRoundsRow {
        try await client.query(
            "dailyQuestionChat:get_daily_question_chat",
            args: QuestionChatRequest(coupleID: coupleID, questionID: questionID)
        )
    }

    nonisolated func liveRounds(coupleID: UUID, questionID: UUID) -> AsyncStream<DailyQuestionChatRoundsRow> {
        ScreenLiveUpdates.values(
            "dailyQuestionChat:get_daily_question_chat",
            args: [
                "p_couple_id": coupleID.uuidString.lowercased(),
                "p_question_id": questionID.uuidString.lowercased()
            ],
            as: DailyQuestionChatRoundsRow.self
        ) { $0 }
    }

    nonisolated func liveMessages(threadID: UUID, subjectID: UUID) -> AsyncStream<ThreadChatMessagePage> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor in
                let live = LiveQueryService(
                    transport: ThreadChatLiveWindowTransport(base: ConvexLiveTransport(connection: .shared))
                )
                let results = live.subscribe(
                    "threads:get_thread_messages",
                    args: [
                        "p_thread_id": threadID.uuidString.lowercased(),
                        "p_limit": Double(ThreadChatMessage.pageSize)
                    ],
                    as: ThreadMessagesPageRow.self
                )
                for await result in results {
                    if case let .value(row) = result,
                       let page = try? row.checkedPage(threadID: threadID, subjectID: subjectID) {
                        continuation.yield(page)
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    nonisolated var editIdentity: EncryptionIdentity? { try? client.encryption.requireIdentity() }

    func editMessage(_ request: EditThreadMessageRequest) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        await client.encryption.waitUntilConfirmed()
        guard let identity = request.identity, try client.encryption.requireOnlineIdentity() == identity else {
            throw ContentProtectionError.revoked
        }
        let batch = ContentRetryBatch()
        try await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            try await ContentRetryBatch.$current.withValue(batch) {
                try await client.mutation("threads:edit_thread_message", args: request)
            }
        }
        batch.finish()
    }

    func actOnViewOnceMessage(
        messageID: UUID,
        action: ThreadChatViewOnceAction,
        operation: SyncClientOperation
    ) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        try await client.mutation(
            "threads:act_on_view_once_message",
            args: ActOnViewOnceMessageRequest(
                messageID: messageID, action: action, operation: ClientOperationFields(operation)
            )
        )
    }

    func deleteMessage(messageID: UUID, operation: SyncClientOperation) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        try await client.mutation(
            "threads:delete_thread_message",
            args: DeleteThreadMessageRequest(messageID: messageID, operation: ClientOperationFields(operation))
        )
    }

    func setTyping(coupleID: UUID, subject: ThreadChatSubject, isTyping: Bool) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        try await client.mutation(
            "chatPresence:set_chat_typing",
            args: ChatPresenceRequest(coupleID: coupleID, subject: subject, flag: .typing(isTyping))
        )
    }

    func setChatOpen(coupleID: UUID, subject: ThreadChatSubject, isOpen: Bool) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        try await client.mutation(
            "chatPresence:set_chat_open",
            args: ChatPresenceRequest(coupleID: coupleID, subject: subject, flag: .open(isOpen))
        )
    }

    func markThreadRead(threadID: UUID, messageID: UUID) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        try await client.mutation(
            "chatPresence:mark_thread_read",
            args: MarkThreadReadRequest(threadID: threadID, messageID: messageID)
        )
    }

    func markAnswerSeen(instanceID: UUID) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        try await client.mutation(
            "chatPresence:mark_daily_answer_seen",
            args: MarkAnswerSeenRequest(instanceID: instanceID)
        )
    }

    nonisolated func livePresence(coupleID: UUID, subject: ThreadChatSubject) -> AsyncStream<ThreadChatPresence> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task { @MainActor in
                let live = LiveQueryService(transport: ConvexLiveTransport(connection: .shared))
                let results = live.subscribe(
                    "chatPresence:get_chat_presence",
                    // The couple chat has no subject id, so the key is left out.
                    args: [
                        "p_couple_id": coupleID.uuidString.lowercased(),
                        "p_subject_kind": subject.kind.rawValue,
                    ].merging(subject.serverID.map { ["p_subject_id": $0.uuidString.lowercased()] } ?? [:]) { $1 },
                    as: PresenceRow.self
                )
                var latest = ThreadChatPresence.none
                for await result in results {
                    switch result {
                    case let .value(row):
                        latest = row.presence
                    case .failure:
                        // While the subscription is down, nobody can say the partner
                        // is still in the chat. Keep the read mark.
                        latest.partnerIsTyping = false
                        latest.partnerIsInChat = false
                    }
                    continuation.yield(latest)
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    func createThreadWithMessage(
        _ payload: CreateChatThreadPayload,
        mediaAssetIDs: [UUID],
        operation: SyncClientOperation
    ) async throws -> ThreadChatMessageResponse {
        try await PaeoniaSignedIn.require(isSignedIn)
        let rows: [ThreadChatMessageResponse] = try await client.mutation(
            payload.subject.kind.createThreadFunction,
            args: CreateThreadMessageRequest(payload: payload, mediaAssetIDs: mediaAssetIDs, operation: operation)
        )
        guard let response = rows.first else { throw ThreadChatServiceError.missingResponse }
        return response
    }

    func sendMessage(
        threadID: UUID,
        payload: SendChatMessagePayload,
        mediaAssetIDs: [UUID],
        operation: SyncClientOperation
    ) async throws -> ThreadChatMessageResponse {
        try await PaeoniaSignedIn.require(isSignedIn)
        let rows: [ThreadChatMessageResponse] = try await client.mutation(
            "threads:send_thread_message",
            args: SendThreadMessageRequest(
                threadID: threadID, payload: payload, mediaAssetIDs: mediaAssetIDs, operation: operation
            )
        )
        guard let response = rows.first else { throw ThreadChatServiceError.missingResponse }
        return response
    }

    func setReaction(on item: ThreadChatItemID, emoji: String?) async throws {
        try await PaeoniaSignedIn.require(isSignedIn)
        guard let target = item.reactionTarget else { throw ThreadChatServiceError.unavailable }
        try await LiveReactionGateway(client: client).setReaction(emoji, on: target)
    }
}
