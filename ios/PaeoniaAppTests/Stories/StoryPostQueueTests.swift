import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

/// Sharing a story saves it on the phone and the queue sends it: it shows at once as sending,
/// every try sends the same upload and post, and a story deleted while it is still sending
/// never reaches the partner.
@MainActor
struct StoryPostQueueTests {
    private let owner = UUID()
    private let couple = UUID()
    private let store = InMemoryPendingSyncOperationRepository()
    private let cache = InMemoryStoriesCache()
    private let gateway = FakeStoriesGateway()

    private static let photo: Data = {
        let size = CGSize(width: 40, height: 30)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format).jpegData(withCompressionQuality: 1) { context in
            UIColor.systemPink.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
    }()

    private func makeModel() async -> StoriesViewModel {
        let model = StoriesViewModel(
            cache: cache,
            gateway: gateway,
            pendingOperationStore: store,
            imageCache: nil,
            operationProvider: MemoryTestOperationProvider()
        )
        await model.configure(ownerUserID: owner, coupleID: couple)
        return model
    }

    private func handler(_ uploader: RecordingStoryUploader) -> PostStoryPendingOperationHandler {
        PostStoryPendingOperationHandler(gateway: gateway, uploader: uploader, cache: cache)
    }

    private func queued() async throws -> PendingSyncOperationSnapshot {
        try #require(try await store.inFlightOperations(ownerUserID: owner, kind: .postStory).first)
    }

    private func context() -> SyncContext {
        SyncContext(session: SyncSession(userID: owner), reason: .localChange, pendingOperationStore: store)
    }

    @Test func aStoryWaitsForTheOneBeforeIt() async throws {
        let model = await makeModel()
        _ = await model.post(.photo(Self.photo), caption: "first")
        let first = try await queued()
        _ = await model.post(.photo(Self.photo), caption: "second")
        let second = try #require(try await store.inFlightOperations(ownerUserID: owner, kind: .postStory).last)
        try await store.markSending(clientOperationID: first.operation.id, at: Date())
        try await store.markRetryableFailure(
            clientOperationID: first.operation.id, failure: PendingSyncFailure(URLError(.notConnectedToInternet)),
            nextRetryAt: .distantFuture, at: Date()
        )

        let sender = handler(RecordingStoryUploader())
        #expect(try await sender.waitsForEarlierWrite(second, context: context()))
        #expect(try await !sender.waitsForEarlierWrite(first, context: context()))
    }

    @Test func anExpiredConfirmationKeepsTheOnlyCopyAndNeverOverwritesAnotherDraft() async throws {
        let model = await makeModel()
        _ = await model.post(.photo(Self.photo), caption: "first")
        let first = try await queued()
        let payload = try #require(PostStoryOperationPayload.decoded(from: first))
        let sender = handler(RecordingStoryUploader())
        let scoped = SyncContext(
            session: SyncSession(userID: owner, activeCoupleID: couple), reason: .startup, pendingOperationStore: store
        )
        #expect(await !sender.recoverUnconfirmed(first, context: context()))
        #expect(await sender.recoverUnconfirmed(first, context: scoped))
        #expect(await sender.recoverUnconfirmed(first, context: scoped))
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == payload)
        try await store.markTerminalFailure(clientOperationID: first.operation.id, errorDescription: "", at: Date())
        _ = await model.post(.photo(Self.photo), caption: "second")
        let second = try await queued()
        #expect(await !sender.recoverUnconfirmed(second, context: scoped))
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == payload)
        await model.retryRefusedPost()
        var restored: StoryDraft?
        await model.beginComposer()?.restoreComposerDraft {
            restored = $0
            return true
        }
        #expect(restored?.caption == "first")
        #expect(await sender.recoverUnconfirmed(second, context: scoped))
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost?.caption == "second")
        #expect(await gateway.posts.isEmpty)
    }

    /// The partner can't have it, so the person must not hear that nobody knows.
    @Test func aStoryWhoseFileNeverArrivedDidNotGo() async throws {
        let model = await makeModel()
        _ = await model.post(.photo(Self.photo), caption: "first")
        let first = try await queued()
        let scoped = SyncContext(
            session: SyncSession(userID: owner, activeCoupleID: couple), reason: .startup, pendingOperationStore: store
        )
        #expect(await handler(RecordingStoryUploader()).recoverUnsent(first, context: scoped))
        let kept = await cache.snapshot(ownerUserID: owner)
        #expect(kept.refusedPost == PostStoryOperationPayload.decoded(from: first))
        #expect(kept.unconfirmedPostID == nil)
    }

    @Test func sharingAStoryQueuesItAndShowsItAtOnceAsSending() async throws {
        let model = await makeModel()

        let posted = await model.post(.photo(Self.photo), caption: "  hello  ")

        #expect(posted)
        let shown = try #require(model.stories.first)
        #expect(model.stories.count == 1)
        #expect(shown.isSending)
        #expect(shown.caption == "hello")
        #expect(shown.authorUserID == owner)
        #expect(try await store.inFlightOperations(ownerUserID: owner, kind: .postStory).count == 1)
        #expect(await gateway.posts.isEmpty)
    }

    @Test func everyTryUploadsTheSameStoryAndTheServersStoryReplacesTheSendingOne() async throws {
        let model = await makeModel()
        _ = await model.post(.photo(Self.photo), caption: "hi")
        let operation = try await queued()
        let uploader = RecordingStoryUploader(failures: 1)

        await #expect(throws: URLError.self) {
            _ = try await handler(uploader).send(operation, context: context())
        }
        let result = try await handler(uploader).send(operation, context: context())

        #expect(result == .succeeded)
        let calls = await uploader.calls
        #expect(calls.count == 2)
        #expect(calls.first == calls.last)
        let upload = try #require(calls.first)
        #expect(upload.media.purpose == .story)
        let posts = await gateway.posts
        #expect(posts.count == 1)
        #expect(posts.first?.id == upload.parentID)
        #expect(posts.first?.mediaAssetID == upload.media.mediaAssetID)
        #expect(posts.first?.operationID == operation.operation.id)
        // The write is still in the queue until the drain records it, and the story shows once.
        await model.reload()
        #expect(model.stories.map(\.id) == [upload.parentID])
        #expect(model.stories.first?.isSending == false)
    }

    @Test func aVideoStoryUploadsItsOwnCopyAsAVideoAndDeletesItOnceSent() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("story.mp4")
        try Data(repeating: 7, count: 64).write(to: file)
        let video = PreparedVideo(fileURL: file, width: 720, height: 1_280, durationMs: 12_500, byteSize: 64)
        let model = await makeModel()

        #expect(await model.post(.video(video), caption: ""))
        // The composer deletes its files when it closes.
        try FileManager.default.removeItem(at: directory)
        let operation = try await queued()
        let queuedFile = try #require(MemoryQueuedUploads.uploads(in: operation).first?.videoFileURL)
        defer { try? FileManager.default.removeItem(at: queuedFile) }
        let uploader = RecordingStoryUploader()
        let result = try await handler(uploader).send(operation, context: context())
        await handler(uploader).didRecordSuccess(of: operation)

        #expect(result == .succeeded)
        let upload = try #require(await uploader.calls.first)
        #expect(upload.media.mimeType == MediaUpload.videoMimeType)
        #expect(upload.media.durationMs == 12_500)
        #expect(upload.media.data == Data(repeating: 7, count: 64))
        #expect(!FileManager.default.fileExists(atPath: queuedFile.path))
    }

    @Test func aStoryTheServerWillNeverTakeOpensAgainInTheComposerWithTheSameMedia() async throws {
        let model = await makeModel()
        _ = await model.post(.photo(Self.photo), caption: "hi")
        let operation = try await queued()
        await gateway.failPosts(with: PaeoniaConvexError.server(code: "23514", message: "story media is not usable"))

        let result = try await handler(RecordingStoryUploader()).send(operation, context: context())
        guard case .terminalFailure = result else {
            Issue.record("Expected the post to be dropped, got \(result)")
            return
        }
        try await store.markTerminalFailure(clientOperationID: operation.operation.id, errorDescription: "", at: Date())
        await model.reload()

        let payload = try #require(PostStoryOperationPayload.decoded(from: operation))
        #expect(model.postFailure?.id == payload.storyID)
        #expect(model.stories.isEmpty)

        await model.retryRefusedPost()

        var restored: StoryDraft?
        await model.beginComposer()?.restoreComposerDraft {
            restored = $0
            return true
        }
        let draft = try #require(restored)
        guard case let .photo(queuedBytes, _, _) = payload.upload.local,
              case let .photo(draftBytes) = draft.media else {
            Issue.record("Expected the refused photo back")
            return
        }
        #expect(draftBytes == queuedBytes)
        #expect(draft.caption == "hi")
        #expect(model.isComposerRequested)
        #expect(model.postFailure?.id == nil)
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == nil)
    }

    @Test func deletingAStoryThatWasNeverTriedTakesItOutOfTheQueue() async throws {
        let model = await makeModel()
        _ = await model.post(.photo(Self.photo), caption: "hi")
        let sending = try #require(model.stories.first)

        #expect(await model.delete(sending))
        await model.reload()

        #expect(model.stories.isEmpty)
        #expect(try await store.inFlightOperations(ownerUserID: owner, kind: .postStory).isEmpty)
        #expect(await gateway.deletedIDs.isEmpty)
    }

    @Test func deletingAStoryAfterATryDeletesItOnTheServerInsteadOfPostingIt() async throws {
        let model = await makeModel()
        _ = await model.post(.photo(Self.photo), caption: "hi")
        let sending = try #require(model.stories.first)
        let tried = try await queued().operation.id
        try await store.markSending(clientOperationID: tried, at: Date())
        try await store.markRetryableFailure(
            clientOperationID: tried,
            failure: PendingSyncFailure(kind: .offline, description: "offline"),
            nextRetryAt: nil,
            at: Date()
        )
        var runs = 0
        model.setSyncAfterLocalChange { runs += 1 }

        #expect(await model.delete(sending))
        await model.reload()
        #expect(model.stories.isEmpty)
        #expect(await gateway.deletedIDs.isEmpty)
        // The run stops a file that iOS is sending.
        #expect(runs == 1)

        let uploader = RecordingStoryUploader()
        let operation = try await queued()
        let result = try await handler(uploader).send(operation, context: context())

        #expect(result == .succeeded)
        #expect(await uploader.calls.isEmpty)
        #expect(await gateway.posts.isEmpty)
        #expect(await gateway.deletedIDs == [sending.id])
        // Until the outbox has recorded the delete, a retry still needs to know about it.
        #expect(await cache.snapshot(ownerUserID: owner).takenBackPostIDs == [sending.id])
        await handler(uploader).didRecordSuccess(of: operation)
        #expect(await cache.snapshot(ownerUserID: owner).takenBackPostIDs.isEmpty)
    }
}

/// Records each upload and fails the first `failures` of them, as a dropped connection would.
actor RecordingStoryUploader {
    nonisolated struct Call: Equatable, Sendable {
        let media: MemoryUploadMedia
        let parentID: UUID
        let reserveOperationID: UUID
        let finalizeOperationID: UUID
    }

    private(set) var calls: [Call] = []
    private var failures: Int

    init(failures: Int = 0) {
        self.failures = failures
    }

    func uploadMedia(
        _ media: MemoryUploadMedia,
        memoryMediaID: UUID,
        coupleID _: UUID,
        reserveOperation: SyncClientOperation,
        finalizeOperation: SyncClientOperation
    ) throws -> MemoryMediaUploadResult {
        calls.append(Call(
            media: media,
            parentID: memoryMediaID,
            reserveOperationID: reserveOperation.id,
            finalizeOperationID: finalizeOperation.id
        ))
        if failures > 0 {
            failures -= 1
            throw URLError(.networkConnectionLost)
        }
        return MemoryMediaUploadResult(memoryMediaID: memoryMediaID, mediaAssetID: media.mediaAssetID ?? UUID())
    }
}

extension RecordingStoryUploader: MemoryMediaUploading {}
