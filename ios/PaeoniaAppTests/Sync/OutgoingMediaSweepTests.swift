import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct OutgoingMediaSweepTests {
    private let root = URL.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    private let pair = EncryptionFixture.Pair()
    private let encryption = PaeoniaEncryption.inMemory()
    private var owner: UUID { pair.alice.id }
    private var uploads: URL { root.appending(path: "sealed") }

    private var files: OutgoingMediaSweep.Files {
        // A fresh store simulates a relaunch. All the files predate this synthetic launch.
        OutgoingMediaSweep.Files(
            chat: root.appending(path: "chat"), memories: root.appending(path: "memories"),
            temporary: root.appending(path: "work"), uploads: EncryptedMediaUploadStore(directory: uploads),
            encryption: encryption, processStart: .distantFuture
        )
    }

    private func store(swiftData: Bool) throws -> any PendingSyncOperationPersisting {
        if !swiftData { return InMemoryPendingSyncOperationRepository() }
        return SwiftDataPendingSyncOperationRepository(container: try PaeoniaLocalStore(inMemory: true).container)
    }

    private func operation() -> SyncClientOperation { .init(clientID: UUID(), clientSequence: 1) }

    private func stage(
        _ bytes: Data, reservation: SyncClientOperation, drawing: Bool = false
    ) async throws -> EncryptedMediaUploadStore.Prepared {
        let item = MediaFileIdentity(
            id: UUID(), ownerUserID: owner, parentID: UUID(), reserveOperationID: reservation.id,
            purpose: drawing ? "game_drawing_payload" : "story_photo", mediaType: drawing ? "drawing_payload" : "video"
        )
        let context = MediaUploadContext(
            item: item, audience: .shared, deviceID: pair.alice.device, coupleID: pair.couple, epochID: pair.epoch
        )
        let metadata: EncryptedMediaMetadata = drawing
            ? .init(mimeType: "application/octet-stream", fileExtension: "pkdrawing")
            : .init(mimeType: "video/mp4", fileExtension: "mp4", width: 32, height: 24, durationMs: 500)
        return try await EncryptedMediaUploadStore(directory: uploads).prepare(
            bytes, metadata: metadata, context: context, encryption: encryption
        )
    }

    private func queueStory(
        _ file: URL, bytes: Data, in pending: any PendingSyncOperationPersisting
    ) async throws -> URL {
        let reserve = operation()
        let prepared = try await stage(bytes, reservation: reserve)
        let item = prepared.reference.item
        let upload = MemoryQueuedUpload(
            mediaAssetID: item.id, memoryMediaID: item.parentID, coupleID: pair.couple,
            local: .video(fileName: file.lastPathComponent), width: 32, height: 24, durationMs: 500,
            accessibilityText: "", reserveOperation: reserve, finalizeOperation: operation()
        )
        let post = PostStoryOperationPayload(
            storyID: item.parentID, caption: nil, upload: upload, createdAt: Date(), deleteOperation: operation()
        )
        let write = operation()
        try await pending.enqueue(.init(
            ownerUserID: owner, operation: write, operationKind: .postStory, idempotencyScope: "post",
            requestData: JSONEncoder().encode(post), coupleID: pair.couple
        ))
        try await pending.markSending(clientOperationID: write.id, at: Date())
        try await pending.markRetryableFailure(
            clientOperationID: write.id, failure: .awaitingAccess(afterSending: true),
            nextRetryAt: .distantFuture, at: Date()
        )
        return prepared.url
    }

    private func queueDrawing(in pending: any PendingSyncOperationPersisting) async throws -> URL {
        let reserve = operation()
        let data = Data("synthetic drawing".utf8)
        let prepared = try await stage(data, reservation: reserve, drawing: true)
        let payload = GameSubmitDrawingPayload(
            gameID: UUID(), roundID: prepared.reference.item.parentID, coupleID: pair.couple, drawingData: data,
            reserveOperation: reserve, finalizeOperation: operation()
        )
        try await pending.enqueue(.init(
            ownerUserID: owner, operation: operation(), operationKind: .submitGameDrawing, idempotencyScope: "drawing",
            requestData: JSONEncoder().encode(payload), coupleID: pair.couple
        ))
        return prepared.url
    }

    @Test(arguments: [false, true])
    func newRelationshipKeepsPreviousVideoAndSealedUploadsWithoutShowingThem(swiftData: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let pending = try store(swiftData: swiftData)
        let target = files
        try FileManager.default.createDirectory(at: target.memories, withIntermediateDirectories: true)
        let video = target.memories.appending(path: "previous.mp4")
        let abandoned = target.memories.appending(path: "unused.mp4")
        let bytes = Data([0, 0, 0, 16]) + Data("ftypisom0000".utf8)
        try bytes.write(to: video)
        try bytes.write(to: abandoned)
        encryption.install(pair.session(for: pair.alice))
        let story = try await queueStory(video, bytes: bytes, in: pending)
        let drawing = try await queueDrawing(in: pending)
        let orphan = try await stage(bytes, reservation: operation()).url
        let sealed = try [story, drawing].map { try Data(contentsOf: $0) }

        let current = EncryptionFixture.Pair().session(for: pair.alice)
        encryption.install(current)
        try await PaeoniaEncryption.$pendingIdentity.withValue(current.identity) {
            for kind in [SyncPendingOperationKind.postStory, .submitGameDrawing] {
                let visible = try await pending.inFlightOperations(ownerUserID: owner, kind: kind)
                #expect(visible.isEmpty)
            }
            await OutgoingMediaSweep.sweep(
                target, ownerUserID: owner,
                token: LocalPrivacyWriteGuard.shared.token(ownerUserID: owner), pending: pending
            ) { .init() }
        }
        #expect(try Data(contentsOf: video) == bytes)
        let after = try [story, drawing].map { try Data(contentsOf: $0) }
        #expect(after == sealed)
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
        #expect(!FileManager.default.fileExists(atPath: orphan.path))
    }

    @Test(arguments: [false, true])
    func previousChatKeepsItsVideoAndRecoveredDraftWhileDiscardingAnOrphan(swiftData: Bool) async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let pending = try store(swiftData: swiftData)
        let target = files
        try FileManager.default.createDirectory(at: target.chat, withIntermediateDirectories: true)
        let video = target.chat.appending(path: "previous.mp4")
        let recovered = target.chat.appending(path: "recovered.mp4")
        let abandoned = target.chat.appending(path: "unused.mp4")
        let bytes = Data("synthetic chat video".utf8)
        for file in [video, recovered, abandoned] { try bytes.write(to: file) }
        let item = ThreadChatAttachmentsPayload.Item(
            kind: .video, local: .file(name: video.lastPathComponent), width: 32, height: 24, durationMs: 500,
            reserveOperation: operation(), finalizeOperation: operation()
        )
        let payload = SendChatMessagePayload(
            subject: .couple, coupleID: pair.couple, threadID: UUID(), body: "",
            attachments: .init(messageID: UUID(), items: [item])
        )
        try await pending.enqueue(.init(
            ownerUserID: owner, operation: operation(), operationKind: .sendThreadMessage, idempotencyScope: "chat",
            requestData: JSONEncoder().encode(payload), coupleID: pair.couple
        ))
        let current = EncryptionFixture.Pair().session(for: pair.alice)
        encryption.install(current)
        await PaeoniaEncryption.$pendingIdentity.withValue(current.identity) {
            await OutgoingMediaSweep.sweep(
                target, ownerUserID: owner,
                token: LocalPrivacyWriteGuard.shared.token(ownerUserID: owner), pending: pending
            ) { .init(chat: [recovered.lastPathComponent]) }
        }
        #expect(try Data(contentsOf: video) == bytes)
        #expect(try Data(contentsOf: recovered) == bytes)
        #expect(!FileManager.default.fileExists(atPath: abandoned.path))
    }

    @Test(arguments: [false, true])
    func cleanupQueryOnlyRetainsUnfinishedOperationsOfTheRequestedOwnerAndKind(swiftData: Bool) async throws {
        let pending = try store(swiftData: swiftData)
        let first = operation()
        let completed = operation()
        let refused = operation()
        let sending = operation()
        let retry = operation()
        for item in [first, completed, refused, sending, retry] {
            try await pending.enqueue(.init(
                ownerUserID: owner, operation: item, operationKind: .sendThreadMessage,
                idempotencyScope: item.id.uuidString, requestData: Data("{}".utf8), coupleID: pair.couple
            ))
        }
        try await pending.enqueue(.init(
            ownerUserID: pair.bob.id, operation: operation(), operationKind: .sendThreadMessage,
            idempotencyScope: "other owner", coupleID: pair.couple
        ))
        try await pending.enqueue(.init(
            ownerUserID: owner, operation: operation(), operationKind: .postStory, idempotencyScope: "other kind"
        ))
        try await pending.markSucceeded(clientOperationID: completed.id, at: Date())
        try await pending.markTerminalFailure(clientOperationID: refused.id, errorDescription: "refused", at: Date())
        try await pending.markSending(clientOperationID: retry.id, at: Date())
        try await pending.resetInFlight(ownerUserID: owner)
        try await pending.markSending(clientOperationID: sending.id, at: Date())
        let result = try await pending.operationsForMediaRetention(ownerUserID: owner, kind: .sendThreadMessage)
        let retained = try #require(result)
        #expect(Set(retained.map(\.operation.id)) == [first.id, sending.id, retry.id])
        let claimed = try #require(retained.first { $0.operation.id == sending.id })
        #expect(try await pending.isSending(claimed))
    }

    @Test func aSweepThatCannotReadTheStoriesDeletesNothing() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appending(path: "stories")
        await FileStoriesCache(directoryURL: folder, mediaCache: nil)
            .save(StoriesSnapshot(takenBackPostIDs: [UUID()]), ownerUserID: owner)
        let saved = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        // Nobody may read the file, as while the phone is locked.
        for file in saved {
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        }
        let stories = FileStoriesCache(directoryURL: folder, mediaCache: nil)
        let drafts = FileThreadChatAttachmentDraftStore(directory: root.appending(path: "drafts"))
        let target = files
        try FileManager.default.createDirectory(at: target.memories, withIntermediateDirectories: true)
        let video = target.memories.appending(path: "refused.mp4")
        try Data("a refused story".utf8).write(to: video)
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
        await OutgoingMediaSweep.sweep(
            target, ownerUserID: owner, token: token, pending: InMemoryPendingSyncOperationRepository()
        ) { [owner] in
            await OutgoingMediaSweep.retained(
                ownerUserID: owner, chatCache: InMemoryThreadChatCache(), chatDrafts: drafts,
                memoryDrafts: makeIsolatedMemoryDraftStore(), storiesCache: stories
            )
        }
        #expect(!saved.isEmpty)
        #expect(FileManager.default.fileExists(atPath: video.path))
    }

    @Test func invalidatedOwnerCannotSweepFilesAfterSignOut() async throws {
        defer { try? FileManager.default.removeItem(at: root) }
        let target = files
        try FileManager.default.createDirectory(at: target.chat, withIntermediateDirectories: true)
        let laterFile = target.chat.appending(path: "new.mp4")
        try Data("new file".utf8).write(to: laterFile)
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
        await OutgoingMediaSweep.sweep(
            target, ownerUserID: owner, token: token, pending: InMemoryPendingSyncOperationRepository()
        ) {
            LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: owner)
            return .init()
        }
        #expect(FileManager.default.fileExists(atPath: laterFile.path))
    }
}
