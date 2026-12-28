import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct StoryRecoveryTests {
    private let pair = EncryptionFixture.Pair()
    private var owner: UUID { pair.alice.id }
    private var couple: UUID { pair.couple }
    private let store = InMemoryPendingSyncOperationRepository()
    private let gateway = FakeStoriesGateway()
    private let uploader = RecordingStoryUploader()
    private let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)

    private var context: SyncContext {
        SyncContext(
            session: SyncSession(userID: owner, activeCoupleID: couple), reason: .startup, pendingOperationStore: store
        )
    }

    private func handler(_ cache: any StoriesCaching) -> PostStoryPendingOperationHandler {
        PostStoryPendingOperationHandler(gateway: gateway, uploader: uploader, cache: cache)
    }

    private func model(_ cache: any StoriesCaching) async -> StoriesViewModel {
        let model = StoriesViewModel(
            cache: cache, gateway: gateway, pendingOperationStore: store, imageCache: nil,
            operationProvider: MemoryTestOperationProvider()
        )
        await model.configure(ownerUserID: owner, coupleID: couple)
        return model
    }

    private func receivedDraft(in model: StoriesViewModel) async -> StoryDraft? {
        let destination: (any StoryComposerDestination)? = model.beginComposer()
        var draft: StoryDraft?
        await destination?.restoreComposerDraft {
            draft = $0
            return true
        }
        return draft
    }

    private func post(
        _ caption: String, video: UUID? = nil, parent: UUID? = nil
    ) -> PostStoryOperationPayload {
        let id = UUID()
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        let source: MemoryQueuedUpload.Local = if let video {
            .video(fileName: "\(video.uuidString.lowercased()).\(MediaUpload.videoFileExtension)")
        } else {
            .photo(Data([1, 2, 3]), mimeType: "image/jpeg", fileExtension: "jpg")
        }
        return PostStoryOperationPayload(
            storyID: id, caption: caption,
            upload: MemoryQueuedUpload(
                mediaAssetID: video ?? UUID(), memoryMediaID: parent ?? id, coupleID: couple,
                local: source, width: 10, height: 10, durationMs: video == nil ? nil : 500,
                accessibilityText: "description", reserveOperation: operation, finalizeOperation: operation
            ),
            createdAt: Date(), deleteOperation: operation
        )
    }

    private func operation(
        _ post: PostStoryOperationPayload, scope: UUID? = nil
    ) throws -> PendingSyncOperationSnapshot {
        PendingSyncOperationSnapshot(
            ownerUserID: owner, operation: SyncClientOperation(clientID: UUID(), clientSequence: 2),
            operationKind: .postStory, idempotencyScope: "story:\((scope ?? post.storyID).uuidString.lowercased())",
            requestHash: nil, requestData: try JSONEncoder().encode(post), status: .sending,
            attemptCount: 2, lastAttemptAt: nil, nextRetryAt: nil, lastError: nil, completedAt: nil, coupleID: couple
        )
    }

    @Test func aLaterRefusalCannotDeleteAnUnconfirmedVideo() async throws {
        let earlier = post("first", video: UUID())
        let file = try #require(earlier.upload.videoFileURL)
        try VideoPreparation.createOutgoingDirectory(file.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([4, 5, 6]).write(to: file)
        let cache = InMemoryStoriesCache()
        let sender = handler(cache)
        #expect(try await sender.recoverUnconfirmed(operation(earlier), context: context))

        let second = try operation(post("later"))
        await gateway.failPosts(with: PaeoniaConvexError.server(code: "23514", message: "refused"))
        await #expect(throws: DeliveryUnconfirmed.self) {
            _ = try await sender.send(second, context: context)
        }

        #expect(await !sender.recoverUnconfirmed(second, context: context))
        let retained = await cache.snapshot(ownerUserID: owner)
        #expect(retained.refusedPost == earlier)
        #expect(retained.unconfirmedPostID == earlier.storyID)
        #expect(try Data(contentsOf: file) == Data([4, 5, 6]))
    }

    @Test func aPurgeDuringTheRefusalCannotRemoveANewerVideo() async throws {
        let cache = InMemoryStoriesCache()
        let newer = post("newer", video: UUID())
        let file = try #require(newer.upload.videoFileURL)
        try VideoPreparation.createOutgoingDirectory(file.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([4, 5, 6]).write(to: file)
        let owner = self.owner
        await gateway.runBeforeAnswer {
            await cache.clearAll()
            await cache.save(StoriesSnapshot(refusedPost: newer), ownerUserID: owner)
        }
        await gateway.failPosts(with: PaeoniaConvexError.server(code: "23514", message: "refused"))
        let old = try operation(post("old"))
        await #expect(throws: DeliveryUnconfirmed.self) {
            _ = try await handler(cache).send(old, context: context)
        }
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == newer)
        #expect(try Data(contentsOf: file) == Data([4, 5, 6]))
    }

    @Test func aDifferentCoupleCannotOpenAnEarlierComposerOrSeeItsSendingStory() async throws {
        let cache = InMemoryStoriesCache()
        let first = post("first")
        await cache.save(
            StoriesSnapshot(refusedPost: first, unconfirmedPostID: first.storyID), ownerUserID: owner
        )
        let pending = try operation(post("pending"))
        try await store.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: pending.operation, operationKind: .postStory,
            idempotencyScope: pending.idempotencyScope, requestData: pending.requestData, coupleID: couple
        ))
        let model = await model(cache)
        #expect(model.stories.first?.caption == "pending")
        await model.retryRefusedPost()
        #expect(model.isComposerRequested)
        model.updateCoupleID(UUID())
        #expect(!model.isComposerRequested)
        #expect(model.stories.isEmpty)
        #expect(await receivedDraft(in: model) == nil)
        await model.reload()
        #expect(model.stories.isEmpty)
        #expect(model.postFailure?.id == nil)
        #expect(model.postFailure?.unconfirmed != true)
    }

    @Test func aRefusalCannotReplaceAComposerThePersonAlreadyRequested() async {
        let cache = InMemoryStoriesCache()
        let earlier = post("held")
        await cache.save(StoriesSnapshot(refusedPost: earlier), ownerUserID: owner)
        let model = await model(cache)
        model.requestComposer()
        await model.retryRefusedPost()
        #expect(await receivedDraft(in: model) == nil)
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == earlier)
    }

    @Test func interruptedCameraStartupKeepsTheDraftDurableAndScoped() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let earlier = post("held", video: UUID())
        let file = try #require(earlier.upload.videoFileURL)
        try VideoPreparation.createOutgoingDirectory(file.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([4, 5, 6]).write(to: file)
        #expect(try await handler(cache).recoverUnconfirmed(operation(earlier), context: context))
        let opening = await model(cache)
        await opening.retryRefusedPost()
        #expect(opening.isComposerRequested)

        let reopened = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let restored = await model(reopened)
        #expect(restored.postFailure?.id == earlier.storyID)
        #expect(restored.postFailure?.unconfirmed == true)
        await restored.retryRefusedPost()
        let draft = try #require(await receivedDraft(in: restored))
        #expect(draft.caption == "held")
        #expect(draft.accessibilityText == "description")
        #expect(try Data(contentsOf: file) == Data([4, 5, 6]))
        #expect(await reopened.snapshot(ownerUserID: owner).refusedPost == nil)
        let operation = try operation(earlier)
        await handler(reopened).didRecordSuccess(of: operation)
        guard case let .video(editing) = draft.media else {
            Issue.record("Expected the restored video")
            return
        }
        defer { try? FileManager.default.removeItem(at: editing.fileURL) }
        #expect(try Data(contentsOf: editing.fileURL) == Data([4, 5, 6]))
    }

    @Test func unsafeOrIncompleteDraftsStayInTheQueue() async throws {
        let cache = InMemoryStoriesCache()
        let sender = handler(cache)
        let badScope = try operation(post("bad scope"), scope: UUID())
        let wrongParent = try operation(post("wrong media parent", parent: UUID()))
        let missing = post("no video", video: UUID())
        let operation = try operation(missing)
        #expect(await !sender.recoverUnconfirmed(badScope, context: context))
        #expect(await !sender.recoverUnconfirmed(wrongParent, context: context))
        #expect(await !sender.recoverUnconfirmed(operation, context: context))
        let file = try #require(missing.upload.videoFileURL)
        try VideoPreparation.createOutgoingDirectory(file.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: file) }
        try Data().write(to: file)
        #expect(await !sender.recoverUnconfirmed(operation, context: context))
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == nil)
    }

    @Test func anUnreadableCacheKeepsItsOriginalBytesAndTheOnlyQueuedCopy() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent(owner.uuidString.lowercased() + ".json")
        let bytes = Data([0, 1, 2])
        try bytes.write(to: file)
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let queued = try operation(post("retained"))
        #expect(await !handler(cache).recoverUnconfirmed(queued, context: context))
        #expect(try Data(contentsOf: file) == bytes)
    }
}

extension StoryRecoveryTests {
    @Test func aComposerThatAlreadyReceivedADraftCannotSendToAnotherCouple() async throws {
        let cache = InMemoryStoriesCache()
        let earlier = post("first")
        await cache.save(StoriesSnapshot(refusedPost: earlier), ownerUserID: owner)
        let model = await model(cache)
        await model.retryRefusedPost()
        let session = try #require(model.beginComposer())
        var received: StoryDraft?
        await session.restoreComposerDraft {
            received = $0
            return true
        }
        let draft = try #require(received)
        #expect(session.isCurrent)
        model.updateCoupleID(UUID())
        let next = try #require(model.beginComposer())
        #expect(!session.isCurrent)
        #expect(await !session.post(draft.media, caption: draft.caption, accessibilityText: draft.accessibilityText))
        session.finish()
        #expect(next.isCurrent)
        #expect(try await store.inFlightOperations(ownerUserID: owner, kind: .postStory).isEmpty)
    }

    @Test func aRejectedOrCancelledHandoffRetainsTheSavedCopy() async throws {
        let cache = InMemoryStoriesCache()
        let earlier = post("first")
        await cache.save(StoriesSnapshot(refusedPost: earlier), ownerUserID: owner)
        let model = await model(cache)
        await model.retryRefusedPost()
        let session = try #require(model.beginComposer())
        await session.restoreComposerDraft { _ in false }
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == earlier)
        let opening = Task {
            await session.restoreComposerDraft { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return true
            }
        }
        await opening.value
        #expect(opening.isCancelled)
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == earlier)
    }

    @Test func aLateCameraCallbackCannotRemoveADifferentDraft() async throws {
        let cache = InMemoryStoriesCache()
        let earlier = post("first")
        let newer = post("later")
        await cache.save(StoriesSnapshot(refusedPost: earlier), ownerUserID: owner)
        let model = await model(cache)
        await model.retryRefusedPost()
        let session = try #require(model.beginComposer())
        await session.restoreComposerDraft { _ in
            await cache.save(StoriesSnapshot(refusedPost: newer), ownerUserID: owner)
            return true
        }
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == newer)
        #expect(model.postFailure?.id == newer.storyID)
        await model.retryRefusedPost()
        await session.restoreComposerDraft { _ in
            Issue.record("A banner retry replaced the current composer")
            return true
        }
    }

    @Test func aPurgeInvalidatesTheOpenEditorAndAStaleRefusal() async throws {
        let cache = InMemoryStoriesCache()
        let earlier = post("retained")
        await cache.save(StoriesSnapshot(refusedPost: earlier), ownerUserID: owner)
        let model = await model(cache)
        await model.retryRefusedPost()
        let session = try #require(model.beginComposer())
        LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: owner)
        await cache.clearAll()
        #expect(!session.isCurrent)
        await session.restoreComposerDraft { _ in
            Issue.record("Presented after sign-out")
            return true
        }
        #expect(await !session.post(.photo(Data([1, 2])), caption: "stale", accessibilityText: ""))
        #expect(try await store.inFlightOperations(ownerUserID: owner, kind: .postStory).isEmpty)
        #expect(await cache.snapshot(ownerUserID: owner) == StoriesSnapshot())
    }

    @Test func inconsistentRelationshipProofCannotUploadOrRecover() async throws {
        let cache = InMemoryStoriesCache()
        let sender = handler(cache)
        let queued = try operation(post("old"))
        let wrong = SyncContext(
            session: SyncSession(userID: owner, activeCoupleID: couple, relationshipCoupleID: UUID()),
            reason: .startup, pendingOperationStore: store
        )
        await #expect(throws: DeliveryUnconfirmed.self) {
            _ = try await sender.send(queued, context: wrong)
        }
        #expect(await !sender.recoverUnconfirmed(queued, context: wrong))
        #expect(await uploader.calls.isEmpty)
        #expect(await gateway.posts.isEmpty)
        #expect(await cache.snapshot(ownerUserID: owner) == StoriesSnapshot())
    }

    @Test func futureOrWrongOwnerCacheCannotBeReplacedByARecoveredPost() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        await cache.save(StoriesSnapshot(refusedPost: post("first")), ownerUserID: owner)
        let file = directory.appendingPathComponent(owner.uuidString.lowercased() + ".json")
        let envelope = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        let queued = try operation(post("later"))
        for field in ["schemaVersion", "ownerUserID"] {
            var changed = envelope
            if field == "schemaVersion" {
                changed[field] = 999
            } else {
                changed[field] = UUID().uuidString
            }
            let bytes = try JSONSerialization.data(withJSONObject: changed)
            try bytes.write(to: file)
            let reopened = FileStoriesCache(directoryURL: directory, mediaCache: nil)
            #expect(await !handler(reopened).recoverUnconfirmed(queued, context: context))
            #expect(try Data(contentsOf: file) == bytes)
        }
    }
}

// A process can stop after preserving the draft but before the outbox records its disposition.
extension StoryRecoveryTests {
    @Test func quittingAfterADeleteResponseCannotTurnARetryIntoAPost() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let withdrawn = post("withdrawn")
        let pending = try operation(withdrawn)
        await cache.save(StoriesSnapshot(takenBackPostIDs: [withdrawn.storyID]), ownerUserID: owner)
        #expect(try await handler(cache).send(pending, context: context) == .succeeded)

        // The outbox still has this send if the app quits before markSucceeded.
        let reopened = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let retry = handler(reopened)
        #expect(try await retry.send(pending, context: context) == .succeeded)
        #expect(await gateway.deletedIDs == [withdrawn.storyID, withdrawn.storyID])
        #expect(await uploader.calls.isEmpty)
        #expect(await gateway.posts.isEmpty)
        await retry.didRecordSuccess(of: pending)
        #expect(await reopened.snapshot(ownerUserID: owner).takenBackPostIDs.isEmpty)
    }

    @Test func anUnreadableWithdrawalDefersThePostUntilTheCacheCanBeRead() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let withdrawn = post("withdrawn")
        let pending = try operation(withdrawn)
        await cache.save(StoriesSnapshot(takenBackPostIDs: [withdrawn.storyID]), ownerUserID: owner)
        let file = directory.appendingPathComponent(owner.uuidString.lowercased() + ".json")
        // The file can't be opened, as while the phone is locked.
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        let sender = handler(FileStoriesCache(directoryURL: directory, mediaCache: nil))
        await #expect(throws: ContentProtectionError.locked) {
            _ = try await sender.send(pending, context: context)
        }
        #expect(await uploader.calls.isEmpty)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        #expect(try await sender.send(pending, context: context) == .succeeded)
        #expect(await gateway.deletedIDs == [withdrawn.storyID])
        #expect(await uploader.calls.isEmpty)
        #expect(await gateway.posts.isEmpty)
    }

    /// The outbox keeps the post behind the paywall, and the app can close before the couple renews.
    @Test func aStoryTakenBackBeforeThePaywallIsDeletedWhenTheCoupleRenews() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let (withdrawn, refused) = (post("withdrawn"), post("refused"))
        let pending = try operation(withdrawn)
        let shared = refused.sendingStory(by: UUID())
        await cache.save(StoriesSnapshot(
            stories: [shared],
            notes: [StoryNote(userID: UUID(), text: "from the partner", createdAt: .now)],
            cursor: StoriesFeedCursor(coupleID: couple, updatedAt: "2026-12-28T20:00:00.000Z", storyID: shared.id),
            refusedPost: refused,
            takenBackPostIDs: [withdrawn.storyID]
        ), ownerUserID: owner)

        try await cache.hideStories()

        let reopened = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        #expect(await reopened.snapshot(ownerUserID: owner) == StoriesSnapshot(
            refusedPost: refused, takenBackPostIDs: [withdrawn.storyID]
        ))
        #expect(try await handler(reopened).send(pending, context: context) == .succeeded)
        #expect(await gateway.deletedIDs == [withdrawn.storyID])
        #expect(await uploader.calls.isEmpty)
        #expect(await gateway.posts.isEmpty)
    }

    /// The server forgets after 30 days whether it took the post. The partner may have the story all the same.
    @Test func aStoryTakenBackIsDeletedAlsoWhenItsReceiptIsGone() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let encryption = PaeoniaEncryption.inMemory()
        encryption.install(pair.session(for: pair.alice))
        let withdrawn = post("withdrawn")
        let written = Date().addingTimeInterval(-31 * 86_400)
        let request = PendingSyncOperationRequest(
            ownerUserID: owner, operation: .init(clientID: UUID(), clientSequence: 2, localCreatedAt: written),
            operationKind: .postStory, idempotencyScope: "story:\(withdrawn.storyID.uuidString.lowercased())",
            requestData: try JSONEncoder().encode(withdrawn), coupleID: couple
        )
        try await store.enqueue(request)
        try await store.markSending(clientOperationID: request.operation.id, at: written)
        try await store.markRetryableFailure(
            clientOperationID: request.operation.id, failure: .awaitingAccess(afterSending: true),
            nextRetryAt: .distantPast, at: written
        )
        await FileStoriesCache(directoryURL: directory, mediaCache: nil)
            .save(StoriesSnapshot(takenBackPostIDs: [withdrawn.storyID]), ownerUserID: owner)
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let drain = PendingSyncOperationDrainStream(
            handlers: [handler(cache)], access: .init { try encryption.requireIdentity() },
            receiptLookup: { _, _, _ in throw ContentProtectionError.expired }
        )
        let opened = SyncContext(session: context.session, reason: .foreground, pendingOperationStore: store)

        // The mark can't be read, as while the phone is locked. The post waits for it.
        let file = directory.appendingPathComponent(owner.uuidString.lowercased() + ".json")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
        try await drain.push(context: opened)
        #expect(await gateway.deletedIDs.isEmpty)

        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try await drain.push(context: opened)
        #expect(await gateway.deletedIDs.contains(withdrawn.storyID))
        #expect(await uploader.calls.isEmpty)
        #expect(await gateway.posts.isEmpty)
        #expect(try await store.inFlightOperations(ownerUserID: owner, kind: .postStory).isEmpty)
        #expect(await cache.snapshot(ownerUserID: owner).takenBackPostIDs.isEmpty)
    }

    @Test func aDamagedCacheDoesNotHoldBackEveryLaterStory() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([0]).write(to: directory.appendingPathComponent(owner.uuidString.lowercased() + ".json"))
        let sender = handler(FileStoriesCache(directoryURL: directory, mediaCache: nil))
        #expect(try await sender.send(operation(post("later")), context: context) == .succeeded)
        #expect(await gateway.posts.count == 1)
    }

    @Test func aStoryDeletedJustAsItsPostSucceedsIsDeletedOnTheServer() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let story = post("too late")
        let pending = try operation(story)
        let sender = handler(cache)
        #expect(try await sender.send(pending, context: context) == .succeeded)
        #expect(await cache.update(ownerUserID: owner, ifGeneration: cache.purgeGeneration) {
            $0.takenBackPostIDs.insert(story.storyID)
        })

        await sender.didRecordSuccess(of: pending)
        #expect(await gateway.deletedIDs == [story.storyID])
        let kept = await cache.snapshot(ownerUserID: owner)
        #expect(kept.stories.isEmpty)
        #expect(kept.takenBackPostIDs.isEmpty)
    }

    /// A post confirmed by its receipt, or one the phone could not save, is not in the cache.
    @Test func aStoryDeletedAsItsPostSucceedsIsDeletedEvenWhenThePhoneHasNoCopy() async throws {
        let cache = InMemoryStoriesCache()
        let story = post("confirmed by its receipt")
        await cache.save(StoriesSnapshot(takenBackPostIDs: [story.storyID]), ownerUserID: owner)

        await handler(cache).didRecordSuccess(of: try operation(story))

        #expect(await gateway.deletedIDs == [story.storyID])
        #expect(await cache.snapshot(ownerUserID: owner).takenBackPostIDs.isEmpty)
    }

    @Test func aStoryDeletedRightAfterItsPostWasRecordedIsDeletedOnTheServer() async throws {
        let cache = InterruptedStoriesCache()
        let story = post("too late")
        let pending = try operation(story)
        try await store.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: pending.operation, operationKind: .postStory,
            idempotencyScope: pending.idempotencyScope, requestData: pending.requestData, coupleID: couple
        ))
        try await store.markSending(clientOperationID: pending.operation.id, at: .now)
        let model = await model(cache)
        let shown = try #require(model.stories.first)
        let sender = handler(cache)
        await cache.beforeNextUpdate { [context, store] in
            _ = try? await sender.send(pending, context: context)
            try? await store.markSucceeded(clientOperationID: pending.operation.id, at: .now)
            await sender.didRecordSuccess(of: pending)
        }

        #expect(await model.delete(shown))

        #expect(await gateway.deletedIDs == [story.storyID])
        #expect(await cache.snapshot(ownerUserID: owner).stories.isEmpty)
        #expect(model.stories.isEmpty)
    }

    @Test func aWithdrawalThatCannotBeSavedReportsFailure() async throws {
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data([0]).write(to: directory)
        let cache = FileStoriesCache(directoryURL: directory, mediaCache: nil)
        let pending = try operation(post("still sending"))
        try await store.enqueue(PendingSyncOperationRequest(
            ownerUserID: owner, operation: pending.operation, operationKind: .postStory,
            idempotencyScope: pending.idempotencyScope, requestData: pending.requestData, coupleID: couple
        ))
        try await store.markSending(clientOperationID: pending.operation.id, at: .now)
        let model = await model(cache)
        let story = try #require(model.stories.first)
        #expect(await !model.delete(story))
        #expect(model.error == .deleteFailed)
        #expect(model.stories.map(\.id) == [story.id])
    }

    @Test func aLateSuccessDoesNotDeleteAVideoStillOwnedByRecovery() async throws {
        let cache = InMemoryStoriesCache()
        let sender = handler(cache)
        let post = post("first", video: UUID())
        let operation = try operation(post)
        let file = try #require(post.upload.videoFileURL)
        try VideoPreparation.createOutgoingDirectory(file.deletingLastPathComponent())
        defer { try? FileManager.default.removeItem(at: file) }
        try Data([1, 2, 3]).write(to: file)
        #expect(await sender.recoverUnconfirmed(operation, context: context))
        await sender.didRecordSuccess(of: operation)
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == post)
        #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
    }

    @Test func aDifferentOwnerOrWithdrawnPostNeverRestores() async throws {
        let cache = InMemoryStoriesCache()
        let sender = handler(cache)
        let post = post("withdrawn")
        let operation = try operation(post)
        let other = SyncContext(
            session: SyncSession(userID: UUID(), activeCoupleID: couple),
            reason: .startup, pendingOperationStore: store
        )
        #expect(await !sender.recoverUnconfirmed(operation, context: other))
        await cache.save(
            StoriesSnapshot(refusedPost: post, takenBackPostIDs: [post.storyID]), ownerUserID: owner
        )
        #expect(await !sender.recoverUnconfirmed(operation, context: context))
        let model = await model(cache)
        await model.retryRefusedPost()
        #expect(model.postFailure?.id == nil)
        #expect(!model.isComposerRequested)
        #expect(await receivedDraft(in: model) == nil)
    }

    @Test func aConfirmedStoryMustMatchTheExpectedAuthorMediaAndScope() async throws {
        let cache = InMemoryStoriesCache()
        let sender = handler(cache)
        let post = post("delivered")
        let queued = try operation(post)
        let cursor = StoriesFeedCursor(coupleID: UUID(), updatedAt: "", storyID: post.storyID)
        var delivered = post.sendingStory(by: owner)
        #expect(delivered.isSending)
        await cache.save(StoriesSnapshot(stories: [delivered]), ownerUserID: owner)
        #expect(await !sender.recoverUnconfirmed(queued, context: context))
        delivered.isSending = false
        await cache.save(StoriesSnapshot(stories: [delivered], cursor: cursor), ownerUserID: owner)
        #expect(await !sender.recoverUnconfirmed(queued, context: context))
        delivered.unreadable = true
        await cache.save(StoriesSnapshot(stories: [delivered]), ownerUserID: owner)
        #expect(await !sender.recoverUnconfirmed(queued, context: context))
        delivered.unreadable = false
        await cache.save(StoriesSnapshot(stories: [delivered]), ownerUserID: owner)
        #expect(await sender.recoverUnconfirmed(queued, context: context))
        #expect(await cache.snapshot(ownerUserID: owner).refusedPost == nil)
    }
}

/// Runs work right before it saves a change, such as a send that ends at that moment.
private actor InterruptedStoriesCache: StoriesCaching {
    private var stored = StoriesSnapshot()
    private var interruption: (@Sendable () async -> Void)?
    var purgeGeneration: Int { 0 }

    func beforeNextUpdate(_ work: @escaping @Sendable () async -> Void) { interruption = work }
    func snapshot(ownerUserID _: UUID) -> StoriesSnapshot { stored }
    func save(_ snapshot: StoriesSnapshot, ownerUserID _: UUID) { stored = snapshot }
    func clearAll() { stored = StoriesSnapshot() }
    func hideStories() { stored = stored.ownPosts }

    func update(
        ownerUserID _: UUID, ifGeneration _: Int, _ change: @Sendable (inout StoriesSnapshot) -> Void
    ) async -> Bool {
        let work = interruption
        interruption = nil
        await work?()
        change(&stored)
        return true
    }
}
