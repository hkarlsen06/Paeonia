#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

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
    let server: LapsingChatServer
    let queue: SwiftDataPendingSyncOperationRepository
    private(set) var chats: FileThreadChatCache
    let root = URL.temporaryDirectory.appending(path: "ChatLapse-\(UUID().uuidString)")
    private let widgets = WidgetCanvasTestEnvironment()
    private let fixture: LivePurgeFixture
    private let operations = LapseOperations()
    private let keys = EncryptionAccessState.HistoryAccess(archive: UUID(), revision: UUID())
    private var epoch = UUID()
    private var isAtThePaywall = false
    private var videos: [String] = []

    private var chatFiles: URL { root.appending(path: "chats") }

    init() throws {
        server = LapsingChatServer(owner: owner, couple: couple)
        chats = FileThreadChatCache(directoryURL: root.appending(path: "chats"))
        // The launch that finds the lapse has read nothing of the chats yet.
        fixture = try LivePurgeFixture(
            widgetCanvas: widgets.makeService(), memoryMediaURL: root.appending(path: "memory"),
            chats: FileThreadChatCache(directoryURL: root.appending(path: "chats"))
        )
        queue = SwiftDataPendingSyncOperationRepository(container: fixture.localStore.container)
        // A deletion names no couple, so the queue takes it from what the phone last heard.
        let context = ModelContext(queue.container)
        context.insert(LocalAccessSyncSnapshot(
            ownerUserID: owner, relationshipStateData: try JSONSerialization.data(withJSONObject: [
                "couple_id": couple.uuidString, "relationship_status": "active", "member_status": "active",
                "accepted_invite": false
            ])
        ))
        try context.save()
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
        _ = try await HistoryRefresh(
            container: queue.container, chats: chats,
            stories: FileStoriesCache(directoryURL: root.appending(path: "stories"), mediaCache: nil),
            reactions: FileReactionsCache(directoryURL: root.appending(path: "reactions"))
        ).refresh(owner: owner, couple: couple, history: keys)
    }

    /// iOS closed the app, and the person opens it again.
    func relaunch() async throws {
        chats = FileThreadChatCache(directoryURL: chatFiles)
        try await queue.resetInFlight(ownerUserID: owner)
    }

    func changeKey() { epoch = UUID() }

    /// One run of the send queue in airplane mode.
    func drainOffline() async throws {
        await server.fail(URLError(.notConnectedToInternet))
        try await drain(isOffline: true)
        await server.fail(nil)
    }

    /// One run of the send queue.
    func drain(isOffline: Bool = false, reason: SyncRequestReason = .manualRefresh) async throws {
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
            beginBackgroundTime: { {} }, isOffline: { isOffline }, reloadWidgets: { _ in }
        ).push(context: SyncContext(
            session: SyncSession(
                userID: owner, activeCoupleID: isAtThePaywall ? nil : couple, relationshipCoupleID: couple
            ),
            reason: reason, pendingOperationStore: queue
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
    var service: ThreadChatService {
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

    func takeBack(_ message: ThreadChatMessage, hoursAgo: Double = 0) async throws -> ThreadChatDeletionResult {
        try await service.deleteMessage(
            ownerUserID: owner, message: message, operation: operations.makeOperation(hoursAgo: hoursAgo)
        )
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
#endif
