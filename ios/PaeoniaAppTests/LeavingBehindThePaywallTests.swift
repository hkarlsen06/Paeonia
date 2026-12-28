// The purge below also clears the app's own shared caches, as after leaving. Only a simulator's
// throwaway test host may hold them, never a phone with a real person's app data.
#if os(iOS) && targetEnvironment(simulator)
import Foundation
import SwiftData
import Testing
@testable import PaeoniaApp

/// While the paywall shows, the phone keeps what the person made and hasn't sent. It must not outlive the
/// relationship, or the account's time on this phone.
@MainActor
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil))
struct LeavingBehindThePaywallTests {
    enum Leaving: CaseIterable { case partnerLeft, left, signOut, accountDeletion }

    @Test(arguments: Leaving.allCases)
    func nothingUnsentIsLeftOnThePhone(leaving: Leaving) async throws {
        let phone = try PairingPhone()
        defer { phone.cleanUp() }
        let things = try await phone.heldByACouple()
        let media = PairingPhone.UnsentMedia()
        defer { media.removeVideo() }
        try await phone.queue(media)
        await phone.receive("Sleep well")

        await phone.server.answer(phone.unpaid(phone.couple))
        let model = phone.launch(opensSaved: true)
        await model.start()
        #expect(model.state == .pairedPaywalled)
        #expect(await waitUntil { await !phone.hasReceivedWords })
        #expect(try await phone.kinds(of: things).isSuperset(of: [.memory, .queuedMessage, .chatBubble]))
        #expect(try phone.unsentRows() == .init(memories: 1, writes: 5))
        #expect(try phone.filesHold(media.photo))
        #expect(try phone.filesHold(media.voice))

        // Every purge test in this process empties the one folder that the app has for these.
        try media.saveVideo()
        switch leaving {
        case .partnerLeft, .left:
            await phone.server.answer(phone.ended(leaving == .left ? .left : .partnerLeft))
            await model.refreshAfterPairingChange()
        case .signOut: await model.signOut()
        case .accountDeletion: await model.deleteAccount()
        }

        #expect(await waitUntil { (try? await phone.kinds(of: things).isEmpty) == true })
        #expect(try phone.unsentRows() == .init(memories: 0, writes: 0))
        #expect(await phone.chats.messages(ownerUserID: phone.owner, subjectID: ThreadChatSubject.coupleChatID).isEmpty)
        #expect(try !phone.filesHold(media.photo))
        #expect(try !phone.filesHold(media.voice))
        #expect(!media.hasVideo)
        await phone.close(model)
    }
}

private extension PairingPhone {
    /// Three messages that no try has sent, each with bytes that no other file has.
    struct UnsentMedia {
        let photo = Data("a photo \(UUID())".utf8)
        let voice = Data("a voice \(UUID())".utf8)
        let video = "\(UUID().uuidString.lowercased()).mp4"

        var hasVideo: Bool { FileManager.default.fileExists(atPath: ThreadChatMediaFiles.url(named: video).path) }

        func saveVideo() throws {
            try FileManager.default.createDirectory(
                at: ThreadChatMediaFiles.directory, withIntermediateDirectories: true
            )
            try Data("a video".utf8).write(to: ThreadChatMediaFiles.url(named: video))
        }

        func removeVideo() { try? FileManager.default.removeItem(at: ThreadChatMediaFiles.url(named: video)) }
    }

    struct UnsentRows: Equatable {
        let memories: Int
        let writes: Int
    }

    func queue(_ media: UnsentMedia) async throws {
        let service = ThreadChatService(
            gateway: ChatTestGateway(threadID: UUID(), messageID: UUID()), cache: chats, pendingOperationStore: queue
        )
        try media.saveVideo()
        for copy in [ThreadChatAttachment.LocalCopy.bytes(media.photo), .file(name: media.video)] {
            let isVideo = copy == .file(name: media.video)
            _ = try await service.queueMessage(
                ownerUserID: owner, coupleID: couple, subject: .couple, threadID: UUID(), body: "",
                attachments: ThreadChatAttachmentsPayload(messageID: UUID(), items: [.init(
                    kind: isVideo ? .video : .photo, local: copy, width: 4, height: 3,
                    durationMs: isVideo ? 2_000 : nil, reserveOperation: operation(), finalizeOperation: operation()
                )]),
                createThread: false, replyTo: nil, operation: operation()
            )
        }
        _ = try await service.queueVoiceMessage(
            ownerUserID: owner, coupleID: couple, subject: .couple, threadID: UUID(),
            voice: ThreadChatVoicePayload(
                messageID: UUID(), data: media.voice, durationMs: 900, reserveOperation: operation(),
                finalizeOperation: operation(), transcript: "Good night"
            ),
            createThread: false, replyTo: nil, operation: operation()
        )
    }

    func receive(_ body: String) async {
        await chats.append(ThreadChatMessage(
            id: UUID(), threadID: UUID(), subjectID: ThreadChatSubject.coupleChatID, senderUserID: UUID(), body: body,
            createdAt: .now, clientOperationID: nil, delivery: .sent
        ), ownerUserID: owner)
    }

    var hasReceivedWords: Bool {
        get async {
            await chats.messages(ownerUserID: owner, subjectID: ThreadChatSubject.coupleChatID)
                .contains { $0.senderUserID != owner }
        }
    }

    func unsentRows() throws -> UnsentRows {
        let context = ModelContext(fixture.localStore.container)
        let owner = owner
        return UnsentRows(
            memories: try context.fetchCount(FetchDescriptor<LocalMemoryRecord>(
                predicate: #Predicate { $0.ownerUserID == owner }
            )),
            writes: try context.fetchCount(FetchDescriptor<LocalPendingSyncOperation>(
                predicate: #Predicate { $0.ownerUserID == owner }
            ))
        )
    }

    /// The chat files have the bytes as text.
    func filesHold(_ bytes: Data) throws -> Bool {
        let text = Data(bytes.base64EncodedString().utf8)
        return try FileManager.default.subpathsOfDirectory(atPath: root.path).contains { path in
            guard let file = try? Data(contentsOf: root.appending(path: path)) else { return false }
            return file.contains(bytes) || file.contains(text)
        }
    }
}
#endif
