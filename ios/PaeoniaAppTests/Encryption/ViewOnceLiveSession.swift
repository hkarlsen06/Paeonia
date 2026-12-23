#if DEBUG && targetEnvironment(simulator)
import Foundation
@testable import PaeoniaApp

/// Part of app-live. Two installations send, open and keep one-time photos in a chat that
/// already exists, through the app's own upload, gateway and download code.
@MainActor
struct ViewOnceLiveSession {
    private typealias Failure = SimulatorProofFailure

    private let sender: PaeoniaConvexClient
    private let recipient: PaeoniaConvexClient
    private let author: EncryptionIdentity
    private let reader: EncryptionIdentity
    private let couple: UUID
    private let sending: LiveThreadChatGateway
    private let receiving: LiveThreadChatGateway
    private let files = URL.temporaryDirectory.appending(path: UUID().encryptionID)
    private let sequenceID = UUID()

    init(sender: PaeoniaConvexClient, recipient: PaeoniaConvexClient) throws {
        self.sender = sender
        self.recipient = recipient
        author = try sender.encryption.requireOnlineIdentity()
        reader = try recipient.encryption.requireOnlineIdentity()
        guard let shared = author.coupleID, reader.coupleID == shared else { throw Failure.membership }
        couple = shared
        sending = LiveThreadChatGateway(client: sender, isSignedIn: { true })
        receiving = LiveThreadChatGateway(client: recipient, isSignedIn: { true })
    }

    func check() async throws {
        defer { try? FileManager.default.removeItem(at: files) }
        let first = try await sending.createThreadWithMessage(
            CreateChatThreadPayload(subject: .couple, coupleID: couple, body: "First"),
            mediaAssetIDs: [], operation: next(1)
        )
        let photo = try EncryptedMediaTests.photo()

        let seen = try await send(photo, in: first.threadID, from: 2)
        let unopened = try await message(seen, in: first.threadID, using: receiving)
        guard unopened.viewOnce == .unopened, try await download(unopened, using: recipient) == photo else {
            throw Failure.stage("one-time photo before opening")
        }
        guard try await download(unopened, using: sender) == nil else { throw Failure.stage("sender reads it again") }
        try await receiving.actOnViewOnceMessage(messageID: seen, action: .open, operation: next(1))
        for gateway in [sending, receiving] {
            let opened = try await message(seen, in: first.threadID, using: gateway)
            guard opened.viewOnce == .opened, opened.mediaAssetIDs.isEmpty else {
                throw Failure.stage("one-time photo after opening")
            }
        }
        guard try await download(unopened, using: recipient) == nil else { throw Failure.stage("second look") }

        let kept = try await send(photo, in: first.threadID, from: 5)
        try await receiving.actOnViewOnceMessage(messageID: kept, action: .open, operation: next(2))
        try await receiving.actOnViewOnceMessage(messageID: kept, action: .save, operation: next(3))
        for (gateway, client) in [(sending, sender), (receiving, recipient)] {
            let saved = try await message(kept, in: first.threadID, using: gateway)
            guard saved.viewOnce == nil, saved.savedByUserID == reader.userID,
                  try await download(saved, using: client) == photo else { throw Failure.stage("kept photo") }
        }
    }

    private func send(_ photo: Data, in thread: UUID, from sequence: Int64) async throws -> UUID {
        let metadata = EncryptedMediaTests.jpeg
        guard let width = metadata.width, let height = metadata.height else { throw Failure.stage("input") }
        let messageID = UUID(), reserve = next(sequence), finalize = next(sequence + 1)
        let uploads = LiveDailyAnswerMediaUploadService(client: sender, reservedParentKind: "thread_message_media")
        let asset = try await uploads.uploadMedia(
            DailyAnswerUploadMedia(
                data: photo, purpose: .threadPhoto, mimeType: metadata.mimeType, fileExtension: metadata.fileExtension,
                width: width, height: height
            ),
            answerID: messageID, coupleID: couple, reserveOperation: reserve, finalizeOperation: finalize
        )
        let item = ThreadChatAttachmentsPayload.Item(
            kind: .photo, local: .bytes(photo), width: width, height: height,
            reserveOperation: reserve, finalizeOperation: finalize
        )
        let sent = try await sending.sendMessage(
            threadID: thread,
            payload: SendChatMessagePayload(
                subject: .couple, coupleID: couple, threadID: thread, body: "",
                attachments: .init(messageID: messageID, items: [item]), viewOnce: true
            ),
            mediaAssetIDs: [asset], operation: next(sequence + 2)
        )
        guard sent.threadID == thread, sent.messageID == messageID else { throw Failure.stage("one-time photo send") }
        return messageID
    }

    private func message(_ id: UUID, in thread: UUID, using gateway: LiveThreadChatGateway) async throws
        -> ThreadChatMessage {
        let page = try await gateway.loadMessages(
            threadID: thread, subjectID: ThreadChatSubject.coupleChatID, before: nil
        )
        guard let message = page.messages.first(where: { $0.id == id }), message.unreadable != true,
              message.senderUserID == author.userID else { throw Failure.stage("one-time photo row") }
        return message
    }

    /// Every download starts from an empty cache, so only the server's answer counts.
    private func download(_ message: ThreadChatMessage, using client: PaeoniaConvexClient) async throws -> Data? {
        guard let attachment = message.attachments?.first, let context = attachment.mediaContext else {
            throw Failure.stage("one-time photo attachment")
        }
        let images = DailyAnswerMediaImageService(
            client: client, directoryURL: files.appending(path: UUID().encryptionID)
        )
        return await images.imageData(for: attachment.mediaAssetID, context: context)
    }

    private func next(_ sequence: Int64) -> SyncClientOperation {
        SyncClientOperation(clientID: sequenceID, clientSequence: sequence)
    }
}
#endif
