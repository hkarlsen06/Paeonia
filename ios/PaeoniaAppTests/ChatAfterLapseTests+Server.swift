#if os(iOS) && targetEnvironment(simulator)
import Foundation
@testable import PaeoniaApp

/// Refuses the way the server does, before it looks at the message.
actor LapsingChatServer: ThreadChatGateway {
    nonisolated let threadID = UUID()
    private let owner: UUID
    private let couple: UUID
    /// What the partner can read.
    private(set) var messages: [ThreadChatMessage] = []
    private var receipts: [UUID: OperationAcknowledgment] = [:]
    private var losesAnswers = false
    private var losesRequests = false
    /// Tries that the phone gave up on and the network still has.
    private var onTheirWay: [@Sendable (isolated LapsingChatServer) throws -> Void] = []
    /// The message each deletion named, by its operation ID.
    private var deletions: [UUID: UUID] = [:]
    private var deletionFailure: (any Error)?
    /// Every request to delete a message, also a refused one.
    private(set) var deletionTries = 0
    /// Every send with what the person wrote or picked that left the phone, whatever became of it.
    private(set) var tries: [UUID] = []
    private var deletesWithoutSubscription = true
    /// The sends that reached the partner, in order.
    private(set) var arrived: [UUID] = []
    private var isPaid = true
    private var answersAboutAccess = true
    private var deleted: Set<ThreadChatSubject> = []
    private var failure: (any Error)?

    init(owner: UUID, couple: UUID) {
        self.owner = owner
        self.couple = couple
    }

    func endSubscription() { isPaid = false }
    func renew() { isPaid = true }
    func delete(_ subject: ThreadChatSubject) { deleted.insert(subject) }
    func answersAboutAccess(_ answers: Bool) { answersAboutAccess = answers }
    func fail(_ error: (any Error)?) { failure = error }
    func failDeletions(_ error: (any Error)?) { deletionFailure = error }
    func losesAnswers(_ loses: Bool) { losesAnswers = loses }

    /// The phone hears nothing about a send, and it gets here with `deliverLateTries`.
    func losesRequests(_ loses: Bool) { losesRequests = loses }

    func dropLateTries() { onTheirWay = [] }

    func deliverLateTries() {
        let late = onTheirWay
        onTheirWay = []
        for attempt in late { try? attempt(self) }
    }

    /// An operation ID is taken once, whatever the kind (`runClientOperation`). The server remembers it for 30 days.
    private func requireFree(_ operation: SyncClientOperation, besides messageID: UUID? = nil) throws {
        guard !operation.outsideReceiptWindow else { return }
        let isTaken = messageID == nil ? deletions[operation.id] != nil
            : receipts[operation.id] != nil || deletions[operation.id].map { $0 != messageID } == true
        if isTaken { throw PaeoniaConvexError.operationTaken }
    }

    /// The server keeps a receipt for 30 days, and says when it has none.
    func receipt(for operation: SyncClientOperation) throws -> OperationAcknowledgment {
        if let failure { throw failure }
        guard !operation.outsideReceiptWindow else {
            throw PaeoniaConvexError.server(
                code: PaeoniaConvexError.accessDeniedCode, message: "operation receipt unavailable"
            )
        }
        return receipts[operation.id] ?? OperationAcknowledgment(committed: false)
    }

    func deletesWithoutSubscription(_ deletes: Bool) { deletesWithoutSubscription = deletes }

    func hasAccess(coupleID _: UUID) throws -> Bool {
        if let failure { throw failure }
        guard answersAboutAccess else { throw URLError(.badServerResponse) }
        return isPaid
    }

    func upload() throws -> UUID {
        if let failure { throw failure }
        guard isPaid else { throw refusal("couple") }
        return UUID()
    }

    func finishedUpload(of messageID: UUID) throws -> UUID? {
        if let failure { throw failure }
        guard isPaid else { throw refusal("couple") }
        return messages.contains { $0.id == messageID } ? UUID() : nil
    }

    func createThreadWithMessage(
        _ payload: CreateChatThreadPayload, mediaAssetIDs: [UUID], operation: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        let access = switch payload.subject {
        case .memory: "memory"
        case .story: "story"
        case .question, .game, .couple: "couple"
        }
        return try accept(payload, mediaAssetIDs, by: operation, threadID: UUID(), asking: access)
    }

    func sendMessage(
        threadID: UUID, payload: SendChatMessagePayload, mediaAssetIDs: [UUID], operation: SyncClientOperation
    ) throws -> ThreadChatMessageResponse {
        try accept(payload, mediaAssetIDs, by: operation, threadID: threadID, asking: "thread")
    }

    private func accept(
        _ payload: some ChatMessagePayload & Sendable, _ mediaAssetIDs: [UUID], by operation: SyncClientOperation,
        threadID: UUID, asking access: String
    ) throws -> ThreadChatMessageResponse {
        tries.append(operation.id)
        if let failure { throw failure }
        if losesRequests {
            onTheirWay.append { server in
                _ = try server.take(payload, mediaAssetIDs, by: operation, threadID: threadID, asking: access)
            }
            throw URLError(.networkConnectionLost)
        }
        return try take(payload, mediaAssetIDs, by: operation, threadID: threadID, asking: access)
    }

    private func take(
        _ payload: some ChatMessagePayload & Sendable, _ mediaAssetIDs: [UUID], by operation: SyncClientOperation,
        threadID: UUID, asking access: String
    ) throws -> ThreadChatMessageResponse {
        guard isPaid, !deleted.contains(payload.subject) else { throw refusal(access) }
        try requireFree(operation)
        let messageID = payload.voice?.messageID ?? payload.attachments?.messageID ?? operation.id
        if let answer = receipts[operation.id], let threadID = answer.threadID {
            return ThreadChatMessageResponse(threadID: threadID, messageID: messageID)
        }
        receipts[operation.id] = OperationAcknowledgment(
            committed: true, threadID: threadID, messageID: messageID, mediaAssetIDs: mediaAssetIDs
        )
        arrived.append(operation.id)
        messages.append(ThreadChatMessage(
            id: messageID, threadID: threadID, subjectID: payload.subject.id, senderUserID: owner,
            body: payload.body, createdAt: operation.localCreatedAt, clientOperationID: nil, delivery: .sent
        ))
        if losesAnswers { throw URLError(.networkConnectionLost) }
        return ThreadChatMessageResponse(threadID: threadID, messageID: messageID)
    }

    /// Asks in the order that `delete_thread_message` does.
    func deleteMessage(messageID: UUID, operation: SyncClientOperation) throws {
        deletionTries += 1
        if let failure = failure ?? deletionFailure { throw failure }
        try requireFree(operation, besides: messageID)
        try remove(messageID)
        deletions[operation.id] = messageID
        if losesAnswers { throw URLError(.networkConnectionLost) }
    }

    private func remove(_ messageID: UUID) throws {
        guard let message = messages.first(where: { $0.id == messageID }) else { return }
        guard message.senderUserID == owner else {
            throw PaeoniaConvexError.server(code: "42501", message: "only the sender can delete a message")
        }
        guard isPaid || deletesWithoutSubscription, deleted.isEmpty else { throw refusal("thread") }
        messages.removeAll { $0.id == messageID }
    }

    private func refusal(_ access: String) -> PaeoniaConvexError {
        .server(code: "42501", message: "active entitled \(access) access is required")
    }

    func loadThreadSummaryPage(after _: ThreadSummaryCursor?) throws -> ThreadSummaryPage {
        guard isPaid, failure == nil else { throw ThreadChatServiceError.unavailable }
        let (last, changedAt) = (messages.last, Date(timeIntervalSince1970: 3))
        return ThreadSummaryPage(
            changes: [.init(threadID: threadID, summary: ThreadChatSummary(
                threadID: threadID, coupleID: couple, subject: .couple, createdAt: Date(timeIntervalSince1970: 1),
                updatedAt: changedAt, lastMessageID: last?.id, lastMessageAt: last?.createdAt,
                lastMessageSenderUserID: last?.senderUserID, lastMessageBody: last?.body
            ))],
            cursor: ThreadSummaryCursor(coupleID: couple, updatedAt: changedAt, threadID: threadID)
        )
    }

    func loadMessages(
        threadID _: UUID, subjectID _: UUID, before _: ThreadChatMessageCursor?
    ) throws -> ThreadChatMessagePage {
        guard isPaid, failure == nil else { throw ThreadChatServiceError.unavailable }
        return ThreadChatMessagePage(messages: messages, hasMore: false)
    }
}

struct LapsingUploads: DailyAnswerMediaUploading {
    let server: LapsingChatServer

    /// A message that the server has was sent with every one of its uploads.
    func finishedUpload(
        of _: DailyAnswerUploadMedia, answerID: UUID, coupleID _: UUID, reserveOperation _: SyncClientOperation
    ) async throws -> UUID? {
        try await server.finishedUpload(of: answerID)
    }

    func uploadMedia(
        _: DailyAnswerUploadMedia, answerID _: UUID, coupleID _: UUID, reserveOperation _: SyncClientOperation,
        finalizeOperation _: SyncClientOperation
    ) async throws -> UUID {
        try await server.upload()
    }
}
#endif
