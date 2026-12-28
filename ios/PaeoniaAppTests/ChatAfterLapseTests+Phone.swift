#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

/// One phone across launches, with the app's own send queue, chat files, drain and paywall purge. Only the
/// server is the test's.
@MainActor
final class LapsePhone {
    enum Writing: CaseIterable {
        case text, photo, video, voice, viewOnce
    }

    let owner = UUID()
    let partner = UUID()
    let couple = UUID()
    let server = LapsingChatServer()
    let queue: SwiftDataPendingSyncOperationRepository
    private(set) var chats: FileThreadChatCache
    private let root = URL.temporaryDirectory.appending(path: "ChatLapse-\(UUID().uuidString)")
    private let widgets = WidgetCanvasTestEnvironment()
    private let fixture: LivePurgeFixture
    private let operations = LapseOperations()
    private var epoch = UUID()
    private var isAtThePaywall = false
    private var videos: [String] = []

    private var chatFiles: URL { root.appending(path: "chats") }

    init() throws {
        chats = FileThreadChatCache(directoryURL: root.appending(path: "chats"))
        // The launch that finds the lapse has read nothing of the chats yet.
        fixture = try LivePurgeFixture(
            widgetCanvas: widgets.makeService(), memoryMediaURL: root.appending(path: "memory"),
            chats: FileThreadChatCache(directoryURL: root.appending(path: "chats"))
        )
        queue = SwiftDataPendingSyncOperationRepository(container: fixture.localStore.container)
    }

    func cleanUp() {
        try? FileManager.default.removeItem(at: root)
        try? FileManager.default.removeItem(at: widgets.containerURL.deletingLastPathComponent())
        for name in videos { try? FileManager.default.removeItem(at: ThreadChatMediaFiles.url(named: name)) }
    }

    /// The subscription is out on this phone too, and the app is opened again after that.
    func meetsThePaywall(scope: LocalPrivacyPurgeScope = .relationshipAccessHidden) async throws {
        isAtThePaywall = true
        #expect(await fixture.purger.purge(ownerUserID: owner, scope: scope) == .completed)
        try await relaunch()
    }

    /// The app opens with the subscription, and the chat list comes from the server again.
    func comesBack() async throws {
        isAtThePaywall = false
        try await relaunch()
        await chats.saveSummaries([summary(of: .couple, couple: couple, thread: server.threadID)], ownerUserID: owner)
    }

    private func relaunch() async throws {
        chats = FileThreadChatCache(directoryURL: chatFiles)
        try await queue.resetInFlight(ownerUserID: owner)
    }

    func changeKey() { epoch = UUID() }

    /// One run of the send queue.
    func drain() async throws {
        for name in videos { try saveVideo(name) }
        let identity = EncryptionIdentity(
            userID: owner, deviceID: owner, coupleID: couple, partnerID: partner, epochID: epoch
        )
        let uploads = LapsingUploads(server: server)
        try await PendingSyncOperationDrainStream(
            handlers: [
                CreateChatThreadOperationHandler(gateway: server, cache: chats, mediaUploadService: uploads),
                SendChatMessageOperationHandler(gateway: server, cache: chats, mediaUploadService: uploads),
                DeleteChatMessageOperationHandler(gateway: server, cache: chats)
            ],
            access: PendingSyncAccess { identity },
            receiptLookup: { [server] operation, _, _ in try await server.receipt(for: operation) },
            beginBackgroundTime: { {} }, reloadWidgets: { _ in }
        ).push(context: SyncContext(
            session: SyncSession(
                userID: owner, activeCoupleID: isAtThePaywall ? nil : couple, relationshipCoupleID: couple
            ),
            reason: .manualRefresh, pendingOperationStore: queue
        ))
    }

    func isIdle() async throws -> Bool {
        var left = 0
        for kind in [SyncPendingOperationKind.createChatThreadWithMessage, .sendThreadMessage, .deleteThreadMessage] {
            left += try await queue.operationsForMediaRetention(ownerUserID: owner, kind: kind)?.count ?? 1
        }
        return left == 0
    }

    /// Every word the chats have on this phone.
    func wordsOnDisk() throws -> String {
        guard FileManager.default.fileExists(atPath: chatFiles.path) else { return "" }
        return try FileManager.default.subpathsOfDirectory(atPath: chatFiles.path)
            .filter { $0.hasSuffix(".json") }
            .map { try String(contentsOf: chatFiles.appending(path: $0), encoding: .utf8) }
            .joined()
    }

    func queueMemory(_ memoryID: UUID) async throws -> SyncClientOperation {
        let operation = operations.makeOperation(hoursAgo: 25)
        try await queue.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: operation, operationKind: .createMemory,
            idempotencyScope: "memory:\(memoryID.uuidString.lowercased())",
            requestData: try JSONEncoder().encode(["memoryID": memoryID]), coupleID: couple
        ))
        return operation
    }
}

/// What the person does in a chat, and sees there.
extension LapsePhone {
    private var service: ThreadChatService {
        ThreadChatService(gateway: server, cache: chats, pendingOperationStore: queue)
    }

    func model(of subject: ThreadChatSubject) async -> ThreadChatViewModel {
        let model = ThreadChatViewModel(
            subject: subject, coupleID: couple,
            participants: DailyChallengeParticipants(
                currentUserID: owner, currentDisplayName: "You", partnerUserID: partner, partnerDisplayName: "Partner"
            ),
            service: service, operationProvider: operations
        )
        await model.prepare()
        return model
    }

    func shown(in subject: ThreadChatSubject) async -> [ThreadChatMessage] { await model(of: subject).messages }

    @discardableResult
    func write(
        _ writing: Writing, in subject: ThreadChatSubject, hoursAgo: Double, isFirst: Bool = false
    ) async throws -> SyncClientOperation {
        let operation = operations.makeOperation(hoursAgo: hoursAgo)
        let threadID = subject == .couple && !isFirst ? server.threadID : nil
        if writing == .voice {
            _ = try await service.queueVoiceMessage(
                ownerUserID: owner, coupleID: couple, subject: subject, threadID: threadID,
                voice: ThreadChatVoicePayload(
                    messageID: UUID(), data: Data("a voice".utf8), durationMs: 900,
                    reserveOperation: operations.makeOperation(), finalizeOperation: operations.makeOperation(),
                    transcript: "Good night"
                ),
                createThread: isFirst, replyTo: nil, operation: operation
            )
        } else if writing == .viewOnce {
            _ = try await service.queueViewOnceMessage(
                ownerUserID: owner, coupleID: couple, subject: subject, threadID: threadID,
                attachments: attachments(of: writing), createThread: isFirst, operation: operation
            )
        } else {
            _ = try await service.queueMessage(
                ownerUserID: owner, coupleID: couple, subject: subject, threadID: threadID, body: "Only for you",
                attachments: writing == .text ? nil : attachments(of: writing), createThread: isFirst, replyTo: nil,
                operation: operation
            )
        }
        return operation
    }

    private func attachments(of writing: Writing) throws -> ThreadChatAttachmentsPayload {
        var copy = ThreadChatAttachment.LocalCopy.bytes(Data("a photo".utf8))
        if writing == .video {
            let name = "\(UUID().uuidString.lowercased()).mp4"
            videos.append(name)
            try saveVideo(name)
            copy = .file(name: name)
        }
        return ThreadChatAttachmentsPayload(messageID: UUID(), items: [.init(
            kind: writing == .video ? .video : .photo, local: copy, width: 4, height: 3,
            durationMs: writing == .video ? 2_000 : nil, reserveOperation: operations.makeOperation(),
            finalizeOperation: operations.makeOperation()
        )])
    }

    /// Every purge test in this process empties the one folder that the app has for these.
    private func saveVideo(_ name: String) throws {
        try FileManager.default.createDirectory(at: ThreadChatMediaFiles.directory, withIntermediateDirectories: true)
        try Data("a video".utf8).write(to: ThreadChatMediaFiles.url(named: name))
    }

    func tryAgain(_ message: ThreadChatMessage, in subject: ThreadChatSubject) async throws {
        let model = await model(of: subject)
        if message.isViewOnce {
            await model.resendViewOnce(message)
        } else if message.voice != nil {
            await model.resendVoice(message)
        } else if message.attachments != nil {
            await model.resendAttachments(message)
        } else {
            #expect(await model.send(message.body, replacingFailed: message.clientOperationID))
        }
        #expect(model.messages.map(\.delivery) == [.sending])
    }

    func takeBack(_ message: ThreadChatMessage) async throws -> ThreadChatDeletionResult {
        try await service.deleteMessage(ownerUserID: owner, message: message, operation: operations.makeOperation())
    }

    /// The partner's words, and the chat in the list.
    func receive(_ body: String, in subject: ThreadChatSubject) async {
        await chats.saveMessages([ThreadChatMessage(
            id: UUID(), threadID: server.threadID, subjectID: subject.id, senderUserID: partner, body: body,
            createdAt: .now, clientOperationID: nil, delivery: .sent
        )], ownerUserID: owner, subjectID: subject.id)
        await chats.saveSummaries([summary(of: subject, couple: couple, thread: server.threadID)], ownerUserID: owner)
    }

    func summary(of subject: ThreadChatSubject, couple: UUID, thread: UUID) -> ThreadChatSummary {
        ThreadChatSummary(
            threadID: thread, coupleID: couple, subject: subject, createdAt: Date(timeIntervalSince1970: 1),
            updatedAt: Date(timeIntervalSince1970: 2), lastMessageID: nil, lastMessageAt: nil,
            lastMessageSenderUserID: nil, lastMessageBody: nil
        )
    }
}

private final class LapseOperations: SyncClientOperationProviding {
    private let clientID = UUID()
    private var sequence: Int64 = 0

    func makeOperation() -> SyncClientOperation { makeOperation(hoursAgo: 0) }

    /// The chat files keep milliseconds.
    func makeOperation(hoursAgo: Double) -> SyncClientOperation {
        sequence += 1
        let written = (Date.now.timeIntervalSince1970 - hoursAgo * 3_600).rounded(.down)
        return SyncClientOperation(
            clientID: clientID, clientSequence: sequence, localCreatedAt: Date(timeIntervalSince1970: written)
        )
    }
}

/// Refuses the way the server does, before it looks at the message.
actor LapsingChatServer: ThreadChatGateway {
    nonisolated let threadID = UUID()
    /// The sends that reached the partner, in order.
    private(set) var arrived: [UUID] = []
    private var receipts: [UUID: OperationAcknowledgment] = [:]
    private var losesAnswers = false
    private var isPaid = true
    private var answersAboutAccess = true
    private var deleted: Set<ThreadChatSubject> = []
    private var failure: (any Error)?

    func endSubscription() { isPaid = false }
    func renew() { isPaid = true }
    func delete(_ subject: ThreadChatSubject) { deleted.insert(subject) }
    func answersAboutAccess(_ answers: Bool) { answersAboutAccess = answers }
    func fail(_ error: (any Error)?) { failure = error }
    func losesAnswers(_ loses: Bool) { losesAnswers = loses }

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
        _ payload: some ChatMessagePayload, _ mediaAssetIDs: [UUID], by operation: SyncClientOperation,
        threadID: UUID, asking access: String
    ) throws -> ThreadChatMessageResponse {
        if let failure { throw failure }
        guard isPaid, !deleted.contains(payload.subject) else { throw refusal(access) }
        arrived.append(operation.id)
        let messageID = payload.voice?.messageID ?? payload.attachments?.messageID ?? operation.id
        receipts[operation.id] = OperationAcknowledgment(
            committed: true, threadID: threadID, messageID: messageID, mediaAssetIDs: mediaAssetIDs
        )
        if losesAnswers { throw URLError(.networkConnectionLost) }
        return ThreadChatMessageResponse(threadID: threadID, messageID: messageID)
    }

    private func refusal(_ access: String) -> PaeoniaConvexError {
        .server(code: "42501", message: "active entitled \(access) access is required")
    }

    func loadThreadSummaryPage(after _: ThreadSummaryCursor?) throws -> ThreadSummaryPage {
        throw ThreadChatServiceError.unavailable
    }

    func loadMessages(
        threadID _: UUID, subjectID _: UUID, before _: ThreadChatMessageCursor?
    ) throws -> ThreadChatMessagePage {
        throw ThreadChatServiceError.unavailable
    }
}

private struct LapsingUploads: DailyAnswerMediaUploading {
    let server: LapsingChatServer

    func uploadMedia(
        _: DailyAnswerUploadMedia, answerID _: UUID, coupleID _: UUID, reserveOperation _: SyncClientOperation,
        finalizeOperation _: SyncClientOperation
    ) async throws -> UUID {
        try await server.upload()
    }
}
#endif
