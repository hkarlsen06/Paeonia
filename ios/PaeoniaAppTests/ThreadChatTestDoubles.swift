import Foundation
import Testing
@testable import PaeoniaApp

/// Wraps the real service and pauses one `hasPendingThreadCreation` call after it has
/// read, so a test can finish a newer read first and then let this older one return.
actor PausingChatService: ThreadChatServicing {
    private let base: ThreadChatService
    private var pausesNextRead = false
    private var pausedRead: CheckedContinuation<Void, Never>?

    init(base: ThreadChatService) {
        self.base = base
    }

    var isPaused: Bool {
        pausedRead != nil
    }

    func pauseNextRead() {
        pausesNextRead = true
    }

    func resumePausedRead() {
        pausedRead?.resume()
        pausedRead = nil
    }

    func hasPendingThreadCreation(ownerUserID: UUID, coupleID: UUID, subjectID: UUID) async -> Bool {
        let result = await base.hasPendingThreadCreation(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            subjectID: subjectID
        )
        if pausesNextRead {
            pausesNextRead = false
            await withCheckedContinuation { pausedRead = $0 }
        }
        return result
    }

    func cachedThreadSummaries(ownerUserID: UUID) async -> [ThreadChatSummary] {
        await base.cachedThreadSummaries(ownerUserID: ownerUserID)
    }

    func refreshThreadSummaries(ownerUserID: UUID) async throws -> [ThreadChatSummary] {
        try await base.refreshThreadSummaries(ownerUserID: ownerUserID)
    }

    func cachedMessages(ownerUserID: UUID, subjectID: UUID) async -> [ThreadChatMessage] {
        await base.cachedMessages(ownerUserID: ownerUserID, subjectID: subjectID)
    }

    func refreshMessages(
        ownerUserID: UUID,
        subjectID: UUID,
        threadID: UUID
    ) async throws -> [ThreadChatMessage] {
        try await base.refreshMessages(ownerUserID: ownerUserID, subjectID: subjectID, threadID: threadID)
    }

    func pendingMessages(ownerUserID: UUID, coupleID: UUID, subjectID: UUID) async -> [ThreadChatMessage] {
        await base.pendingMessages(ownerUserID: ownerUserID, coupleID: coupleID, subjectID: subjectID)
    }

    func discardFailedMessage(ownerUserID: UUID, clientOperationID: UUID) async {
        await base.discardFailedMessage(ownerUserID: ownerUserID, clientOperationID: clientOperationID)
    }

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
    ) async throws -> ThreadChatMessage {
        try await base.queueMessage(
            ownerUserID: ownerUserID,
            coupleID: coupleID,
            subject: subject,
            threadID: threadID,
            body: body,
            attachments: attachments,
            createThread: createThread,
            replyTo: replyTo,
            operation: operation
        )
    }
}

/// Stands in for the messages subscription. Tests push the full message list, like
/// the server pushing a new query result.
final class LiveMessageSource: @unchecked Sendable {
    private let open = LockedBox<AsyncStream<ThreadChatMessagePage>.Continuation?>(nil)
    let subscriptionCount = LockedBox(0)

    func stream() -> AsyncStream<ThreadChatMessagePage> {
        subscriptionCount.mutate { $0 += 1 }
        return AsyncStream { continuation in
            open.mutate { $0 = continuation }
        }
    }

    /// Pushes the whole thread, as when it fits in the newest page.
    func push(_ messages: [ThreadChatMessage]) async {
        await push(
            ThreadChatMessagePage(messages: messages, hasMore: false, oldestAt: messages.first?.createdAt)
        )
    }

    func push(_ page: ThreadChatMessagePage) async {
        _ = await waitUntil { open.value != nil }
        open.value?.yield(page)
    }

    /// Ends the open subscription, as the app does when its keys change. The next push
    /// waits for a new subscription.
    func end() {
        open.mutate { continuation in
            continuation?.finish()
            continuation = nil
        }
    }
}

actor ChatTestGateway: ThreadChatGateway {
    nonisolated let liveSource = LiveMessageSource()
    private let threadID: UUID
    private let messageID: UUID
    private var summaries: [ThreadChatSummary] = []
    private var messages: [ThreadChatMessage] = []
    /// What each load asked for, newest first, so a test can check the cursor.
    private(set) var loadCursors: [ThreadChatMessageCursor?] = []
    private var olderPages: [ThreadChatMessagePage] = []
    private var olderPagesEndInFailure = false
    private var newestPageHasMore = false
    private var shouldFail = false
    private var sendError: (any Error)?
    private var holdsLoads = false
    private var heldLoads = [CheckedContinuation<Void, Never>]()
    private(set) var loadCallCount = 0
    private(set) var createCallCount = 0
    private(set) var sendCallCount = 0
    /// The chats that it has something to put under, or nil for all of them.
    private var known: Set<ThreadChatSubject>?
    /// The chats that somebody has already started.
    private var started: Set<ThreadChatSubject> = []
    /// The operations of the messages that made a chat.
    private(set) var firstMessages: [UUID] = []
    /// The operations of the messages the server took, in the order they arrived.
    private(set) var arrived: [UUID] = []
    /// What they say.
    private(set) var arrivedTexts: [String?] = []
    private(set) var lastMediaAssetIDs: [UUID]?
    private(set) var lastReplyTo: ThreadChatItemID?
    private(set) var answerSeenCallCount = 0
    private var answerSeenFails = false
    private(set) var lastEdit: (messageID: UUID, body: String)?
    private(set) var lastEditRevision: UUID?
    private var editError: (any Error)?
    private var beforeEditReply: (@MainActor @Sendable () -> Void)?
    private var beforeSendReply: (@MainActor @Sendable () async throws -> Void)?
    private(set) var deletedMessageIDs: [UUID] = []
    private var deleteError: (any Error)?
    private var roundsRow: DailyQuestionChatRoundsRow?
    private var gameResultUpdates: [GameConversationResult?] = []
    private var gameTimelinePages: [GameChatTimeline] = []

    func setGameTimelinePages(_ pages: [GameChatTimeline]) {
        gameTimelinePages = pages
    }

    func loadGameTimeline(subject _: GameChatSubject, before _: GameChatTimelineCursor?) throws -> GameChatTimeline {
        guard !gameTimelinePages.isEmpty else { throw ThreadChatServiceError.unavailable }
        return gameTimelinePages.removeFirst()
    }

    func setGameResultUpdates(_ updates: [GameConversationResult?]) {
        gameResultUpdates = updates
    }

    nonisolated func liveGameResults(coupleID _: UUID, source _: GameConversationSource)
        -> AsyncStream<GameConversationResult?>
    {
        AsyncStream { continuation in
            let task = Task {
                for result in await gameResultUpdates { continuation.yield(result) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    init(threadID: UUID, messageID: UUID) {
        self.threadID = threadID
        self.messageID = messageID
    }

    func setRemote(
        summaries: [ThreadChatSummary],
        messages: [ThreadChatMessage]
    ) {
        self.summaries = summaries
        self.messages = messages
    }

    func setFailure(_ shouldFail: Bool) {
        self.shouldFail = shouldFail
    }

    func setRounds(_ row: DailyQuestionChatRoundsRow?) {
        roundsRow = row
    }

    func loadRounds(coupleID _: UUID, questionID _: UUID) throws -> DailyQuestionChatRoundsRow {
        guard let roundsRow else { throw ThreadChatServiceError.unavailable }
        return roundsRow
    }

    func setAnswerSeenFailure(_ fails: Bool) {
        answerSeenFails = fails
    }

    func setEditError(_ error: (any Error)?) {
        editError = error
    }

    func beforeNextEditReply(_ action: @escaping @MainActor @Sendable () -> Void) {
        beforeEditReply = action
    }

    func editMessage(_ request: EditThreadMessageRequest) async throws {
        let action = beforeEditReply
        beforeEditReply = nil
        await action?()
        if let editError { throw editError }
        if shouldFail { throw ChatTestError.requested }
        lastEdit = (request.messageID, request.body)
        lastEditRevision = request.expectedRevision
    }

    func setDeleteError(_ error: (any Error)?) {
        deleteError = error
    }

    func deleteMessage(messageID: UUID, operation _: SyncClientOperation) throws {
        if let deleteError { throw deleteError }
        deletedMessageIDs.append(messageID)
    }

    func markAnswerSeen(instanceID _: UUID) throws {
        answerSeenCallCount += 1
        if answerSeenFails { throw ThreadChatServiceError.unavailable }
    }

    /// Runs while the next send waits for its answer, whatever the answer is.
    func beforeNextSendReply(_ action: @escaping @MainActor @Sendable () async throws -> Void) {
        beforeSendReply = action
    }

    /// Makes only the send calls fail, with the error a real server would produce.
    func setSendError(_ error: (any Error)?) {
        sendError = error
    }

    /// Makes loads stop after they read their result, so a test can change the
    /// cache while a request is out. The result is the data from before the stop.
    func holdLoads() {
        holdsLoads = true
    }

    func releaseLoads() {
        holdsLoads = false
        let waiting = heldLoads
        heldLoads = []
        waiting.forEach { $0.resume() }
    }

    /// The first page holds every remote summary, and a page after a cursor is empty.
    func loadThreadSummaryPage(after cursor: ThreadSummaryCursor?) async throws -> ThreadSummaryPage {
        loadCallCount += 1
        let result = cursor == nil ? summaries : []
        await waitWhileHeld()
        if shouldFail { throw ChatTestError.requested }
        return ThreadSummaryPage(
            changes: result.map { ThreadSummaryPage.Change(threadID: $0.threadID, summary: $0) },
            cursor: result.last.map {
                ThreadSummaryCursor(coupleID: $0.coupleID, updatedAt: $0.updatedAt, threadID: $0.threadID)
            }
        )
    }

    func setPageHasMore(_ hasMore: Bool) {
        newestPageHasMore = hasMore
    }

    /// The pages the next loads with a cursor return, in order.
    func setOlderPages(_ pages: [ThreadChatMessagePage], thenFails: Bool = false) {
        olderPages = pages
        olderPagesEndInFailure = thenFails
    }

    private func nextOlderPage() throws -> ThreadChatMessagePage {
        if olderPages.isEmpty, olderPagesEndInFailure { throw ChatTestError.requested }
        return olderPages.isEmpty ? ThreadChatMessagePage(messages: [], hasMore: false) : olderPages.removeFirst()
    }

    func loadMessages(
        threadID _: UUID,
        subjectID _: UUID,
        before: ThreadChatMessageCursor?
    ) async throws -> ThreadChatMessagePage {
        loadCallCount += 1
        loadCursors.append(before)
        let result = try before == nil
            ? ThreadChatMessagePage(
                messages: messages, hasMore: newestPageHasMore, oldestAt: messages.first?.createdAt
            )
            : nextOlderPage()
        await waitWhileHeld()
        if shouldFail { throw ChatTestError.requested }
        return result
    }

    private func waitWhileHeld() async {
        guard holdsLoads else { return }
        await withCheckedContinuation { heldLoads.append($0) }
    }

    nonisolated func liveMessages(threadID _: UUID, subjectID _: UUID) -> AsyncStream<ThreadChatMessagePage> {
        liveSource.stream()
    }

    /// It refuses a chat about anything else, such as a memory that it doesn't have.
    func knowOnly(_ subjects: Set<ThreadChatSubject>) { known = subjects }

    /// The partner started this chat, so the first message from this phone only goes into it.
    func start(_ chat: ThreadChatSubject) { started.insert(chat) }

    func createThreadWithMessage(
        _ payload: CreateChatThreadPayload,
        mediaAssetIDs: [UUID],
        operation: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        createCallCount += 1
        lastMediaAssetIDs = mediaAssetIDs
        if let sendError { throw sendError }
        if shouldFail { throw ChatTestError.requested }
        guard known?.contains(payload.subject) != false else {
            throw PaeoniaConvexError.server(code: "42501", message: "active entitled memory access is required")
        }
        if started.contains(payload.subject) {
            arrived.append(operation.id)
            arrivedTexts.append(payload.body)
        } else {
            firstMessages.append(operation.id)
        }
        return ThreadChatMessageResponse(threadID: threadID, messageID: messageID)
    }

    func sendMessage(
        threadID _: UUID,
        payload: SendChatMessagePayload,
        mediaAssetIDs: [UUID],
        operation: SyncClientOperation
    ) async throws -> ThreadChatMessageResponse {
        sendCallCount += 1
        lastMediaAssetIDs = mediaAssetIDs
        lastReplyTo = payload.replyTo
        let action = beforeSendReply
        beforeSendReply = nil
        try await action?()
        if let sendError { throw sendError }
        if shouldFail { throw ChatTestError.requested }
        arrived.append(operation.id)
        arrivedTexts.append(payload.body)
        return ThreadChatMessageResponse(threadID: threadID, messageID: messageID)
    }
}
