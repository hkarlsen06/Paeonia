import Foundation
import Observation
#if DEBUG
import OSLog
#endif

/// The couple's stories for the Home ring and the Stories archive in Memories, and both
/// partners' notes for the bubbles over the Home avatars.
///
/// `stories` is the cached server list with this person's queued posts on top, newest first, so
/// both screens show it offline and either partner's story arrives through the live feed. A post
/// shows at once as sending and goes through the queue (`PostStoryPendingOperationHandler`), so it
/// works offline and survives the app closing. Deleting needs a connection, except for a story
/// still sending, whose queued post is taken back. Opening the partner's story marks it seen on
/// this phone at once and tells the server in the background.
@Observable
final class StoriesViewModel {
    private(set) var stories: [Story] = []
    private(set) var notes: [StoryNote] = []
    let replies = StoryReplies()
    private(set) var isSavingNote = false
    private(set) var isPosting = false
    private(set) var error: StoriesError?
    /// A story push asks Home to open this story. The Home strip clears it once it has opened the
    /// story or found that it is gone.
    private(set) var openRequest: StoryOpenRequest?
    /// Asks for the camera tab (`MainTabView+Camera.swift`), which clears it once it opens.
    private(set) var isComposerRequested = false
    /// The retry action and its explanation must refer to the same post.
    struct PostFailure: Equatable {
        let id: UUID
        let unconfirmed: Bool
    }

    private(set) var postFailure: PostFailure?
    private(set) var composerID: UUID?
    /// Grows when Us shows for the first time since a story went from the camera, so the strip plays its wave.
    private(set) var postedWaves = 0
    @ObservationIgnored private var requestedPost: (post: PostStoryOperationPayload, stamp: WriteStamp)?
    /// `stories` holds this person's cached stories, so an empty list means there are none.
    private(set) var hasLoaded = false

    @ObservationIgnored private let cache: any StoriesCaching
    /// Nil when the server client can't be set up (previews), so deleting and notes report a failure.
    @ObservationIgnored private let gateway: (any StoriesGateway)?
    @ObservationIgnored let pendingOperationStore: any PendingSyncOperationPersisting
    @ObservationIgnored private let imageCache: (any MemoryMediaImageCacheWriting)?
    @ObservationIgnored private let operationProvider: any SyncClientOperationProviding
    @ObservationIgnored private var ownerUserID: UUID?
    @ObservationIgnored private var coupleID: UUID?
    @ObservationIgnored private var pendingNote: NoteAttempt?
    @ObservationIgnored private var syncAfterLocalChange: @MainActor () async -> Void = {}
    /// Drops a reload that finished after a newer one started or the account changed.
    @ObservationIgnored private var reloadGeneration = 0
    #if DEBUG
    @ObservationIgnored private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "Stories"
    )
    #endif

    init(
        cache: (any StoriesCaching)? = nil,
        gateway: (any StoriesGateway)? = nil,
        pendingOperationStore: (any PendingSyncOperationPersisting)? = nil,
        imageCache: (any MemoryMediaImageCacheWriting)? = MemoryMediaImageDiskCache(),
        operationProvider: (any SyncClientOperationProviding)? = nil
    ) {
        self.cache = cache ?? FileStoriesCache.shared
        self.gateway = gateway ?? (try? LiveStoriesGateway.live())
        self.pendingOperationStore = pendingOperationStore
            ?? SwiftDataPendingSyncOperationRepository(container: PaeoniaLocalStore.shared.container)
        self.imageCache = imageCache
        self.operationProvider = operationProvider ?? SyncClientOperationFactory.shared
    }

    /// Who the camera in the tab bar sends for.
    var account: CameraSender.Account? {
        guard let ownerUserID, let coupleID else { return nil }
        return CameraSender.Account(userID: ownerUserID, coupleID: coupleID)
    }

    /// Sends what waits in the outbox now.
    func syncNow() async { await syncAfterLocalChange() }

    func setSyncAfterLocalChange(_ handler: @escaping @MainActor () async -> Void) {
        syncAfterLocalChange = handler
    }

    /// Asks the Home strip to open `storyID` in the viewer, with its replies when `showsReplies`.
    func requestOpen(storyID: UUID, showsReplies: Bool) {
        openRequest = StoryOpenRequest(storyID: storyID, showsReplies: showsReplies)
    }

    func consumeOpenRequest() {
        openRequest = nil
    }
}

// MARK: - Composer and recovery

extension StoriesViewModel {
    func requestComposer() {
        isComposerRequested = true
    }

    func playPostedWave() {
        postedWaves += 1
    }

    func consumeComposerRequest() {
        isComposerRequested = false
    }

    func beginComposer() -> StoryComposerSession? {
        guard composerID == nil, let ownerUserID, coupleID != nil else { return nil }
        let session = StoryComposerSession(model: self, owner: ownerUserID)
        composerID = session.id
        return session
    }

    func endComposer(_ id: UUID) {
        guard composerID == id else { return }
        composerID = nil
        requestedPost = nil
    }

    /// Keep the durable copy while the camera opens, even if the app quits in the meantime.
    func retryRefusedPost() async {
        // The camera holds something the person made and never replaces it, so it only opens.
        guard composerID == nil else { return requestComposer() }
        guard let ownerUserID, !isComposerRequested, !isPosting else { return }
        let stamp = await writeStamp()
        let snapshot = await cache.snapshot(ownerUserID: ownerUserID)
        guard let refused = snapshot.refusedPost, refused.upload.coupleID == stamp.coupleID,
              !snapshot.takenBackPostIDs.contains(refused.storyID),
              stamp.generation == (await cache.purgeGeneration), !Task.isCancelled,
              ownerUserID == self.ownerUserID, stamp.coupleID == coupleID,
              !isComposerRequested, composerID == nil, !isPosting else { return }
        guard refused.draft != nil else {
            error = .videoUnreadable
            return
        }
        requestedPost = (refused, stamp)
        requestComposer()
    }

    func restoreComposerDraft(for session: StoryComposerSession, _ receive: (StoryDraft) async throws -> Bool) async {
        guard session.isCurrent, let (post, stamp) = requestedPost, let owner = stamp.ownerUserID else { return }
        let snapshot = await cache.snapshot(ownerUserID: owner)
        guard snapshot.refusedPost == post, !snapshot.takenBackPostIDs.contains(post.storyID),
              stamp.generation == (await cache.purgeGeneration), session.isCurrent, !Task.isCancelled,
              requestedPost?.post == post, let draft = post.draft else { return }
        guard let accepted = try? await receive(draft) else {
            if session.isCurrent { error = .videoUnreadable }
            return
        }
        guard accepted, !Task.isCancelled, session.isCurrent, requestedPost?.post == post else { return }
        requestedPost = nil
        await save(stamp: stamp) { snapshot in
            guard snapshot.refusedPost == post else { return }
            snapshot.refusedPost = nil
            snapshot.unconfirmedPostID = nil
        }
        await reload()
    }
}

// MARK: - Timeline

extension StoriesViewModel {
    func configure(ownerUserID: UUID?, coupleID: UUID?) async {
        if self.ownerUserID != ownerUserID || self.coupleID != coupleID {
            clearPresentation()
        }
        self.ownerUserID = ownerUserID
        self.coupleID = coupleID
        await reload()
    }

    func updateCoupleID(_ coupleID: UUID?) {
        guard self.coupleID != coupleID else { return }
        clearPresentation()
        self.coupleID = coupleID
    }

    private func clearPresentation() {
        reloadGeneration &+= 1
        finishNote()
        replies.clearForPrivacy()
        stories = []
        notes = []
        hasLoaded = false
        postFailure = nil
        requestedPost = nil
        isComposerRequested = false
        composerID = nil
        openRequest = nil
    }

    /// Follows the live feed and the queue, which holds the stories still sending.
    func observeStoreChanges() async {
        for await change in LocalStoreChanges.changes(in: .stories, .pendingOperations) {
            guard !Task.isCancelled else { return }
            guard change.ownerUserID == nil || change.ownerUserID == ownerUserID else { continue }
            await reload()
        }
    }

    func reload() async {
        reloadGeneration &+= 1
        let generation = reloadGeneration
        guard let ownerUserID else {
            stories = []
            notes = []
            return
        }
        var cached = await cache.snapshot(ownerUserID: ownerUserID)
        let queued = await QueuedStoryPost.visible(in: pendingOperationStore, owner: ownerUserID, couple: coupleID)
        guard generation == reloadGeneration, self.ownerUserID == ownerUserID else { return }
        if let cursor = cached.cursor, cursor.coupleID != coupleID {
            cached.stories = []
            cached.notes = []
        }
        stories = StoryTimeline.shown(cached, queued: queued, author: ownerUserID)
        notes = cached.notes
        hasLoaded = true
        let refused = cached.refusedPost.flatMap {
            $0.upload.coupleID == coupleID && !cached.takenBackPostIDs.contains($0.storyID) ? $0.storyID : nil
        }
        postFailure = refused.map { PostFailure(id: $0, unconfirmed: cached.unconfirmedPostID == $0) }
    }

    /// Shares a photo or a prepared video with an optional caption. The story is saved on this
    /// phone and shows at once as sending, and the queue sends it. Returns false and sets `error`
    /// when the media can't be read or saved, so the composer stays open with it.
    func post(_ media: StoryPostMedia, caption: String, accessibilityText: String = "") async -> Bool {
        guard !isPosting else { return false }
        guard let ownerUserID, let coupleID else {
            error = .postFailed
            return false
        }
        isPosting = true
        defer { isPosting = false }

        let privacy = LocalPrivacyWriteGuard.shared.token(ownerUserID: ownerUserID)
        let composer = composerID
        // Read before the caches are written, so a purge meanwhile keeps the video out.
        let videoGeneration = await VideoFileCache.shared?.privacyGeneration ?? 0
        let mediaAssetID = UUID()
        guard let prepared = await StoryQueuedMedia.prepare(media, mediaAssetID: mediaAssetID) else {
            error = media.isVideo ? .videoUnreadable : .photoUnreadable
            return false
        }
        let payload = prepared.makePayload(
            using: operationProvider, mediaAssetID: mediaAssetID, coupleID: coupleID,
            caption: caption, accessibilityText: accessibilityText
        )
        guard self.ownerUserID == ownerUserID, self.coupleID == coupleID, composerID == composer,
              LocalPrivacyWriteGuard.shared.isCurrent(privacy), !Task.isCancelled else {
            MemoryQueuedUploads.deleteFiles(of: [payload.upload])
            return false
        }
        guard await enqueue(payload, ownerUserID: ownerUserID, privacy: privacy) else { return false }
        await didQueue(payload, authorID: ownerUserID, videoGeneration: videoGeneration)
        // Its own task, so closing the composer doesn't cancel the send.
        let sync = syncAfterLocalChange
        Task { await sync() }
        return true
    }

    /// Shows a story the queue holds, from the person's own copy.
    func didQueue(_ payload: PostStoryOperationPayload, authorID: UUID, videoGeneration: UInt64) async {
        await cacheOwnCopy(of: payload, authorID: authorID, videoGeneration: videoGeneration)
        await reload()
    }

    /// Deletes one of this person's stories for both partners. A story still sending is taken
    /// back from the queue instead, because a delete that reached the server before its post
    /// would let the post make it again.
    func delete(_ story: Story) async -> Bool {
        guard let ownerUserID, story.authorUserID == ownerUserID else { return false }
        let stamp = await writeStamp()
        if await !cache.snapshot(ownerUserID: ownerUserID).stories.contains(where: { $0.id == story.id }) {
            guard let queued = try? await pendingOperationStore.inFlightOperations(
                ownerUserID: ownerUserID, kind: .postStory
            ) else {
                error = .deleteFailed
                return false
            }
            if let post = queued.compactMap(QueuedStoryPost.init).first(where: { $0.payload.storyID == story.id }) {
                return await takeBack(post, stamp: stamp)
            }
        }
        guard let gateway else { return false }
        do {
            try await gateway.delete(id: story.id, operation: operationProvider.makeOperation())
            await save(stamp: stamp) { snapshot in snapshot.stories.removeAll { $0.id == story.id } }
            PaeoniaHaptics.destructiveActionConfirmed()
            return true
        } catch {
            #if DEBUG
            logger.error("Deleting a story failed: \(error.logDescription)")
            #endif
            self.error = PaeoniaFailure(error) == .offline ? .deleteOffline : .deleteFailed
            return false
        }
    }

    /// Marks the partner's story as opened. The ring updates at once. A failed send undoes
    /// the mark, so the ring stays bright and the next open tries again.
    func markSeen(_ story: Story) {
        // The viewer can hold a copy from before the mark.
        let latest = stories.first { $0.id == story.id } ?? story
        guard story.authorUserID != ownerUserID, latest.seenAt == nil, let gateway else { return }
        let seenAt = Date()
        Task {
            let stamp = await writeStamp()
            await save(stamp: stamp) { snapshot in
                if let index = snapshot.stories.firstIndex(where: { $0.id == story.id }),
                   snapshot.stories[index].seenAt == nil {
                    snapshot.stories[index].seenAt = seenAt
                }
            }
            do {
                try await gateway.markSeen(id: story.id)
            } catch {
                await save(stamp: stamp) { snapshot in
                    if let index = snapshot.stories.firstIndex(where: { $0.id == story.id }),
                       snapshot.stories[index].seenAt == seenAt {
                        snapshot.stories[index].seenAt = nil
                    }
                }
            }
        }
    }

    func clearError() {
        error = nil
    }

    private struct NoteAttempt {
        let operation: SyncClientOperation
        let digest: String?
        let purgeGeneration: Int
        let sealed = ContentRetryBatch()
    }

    private func finishNote() {
        pendingNote?.sealed.finish()
        pendingNote = nil
    }

    /// Sets this person's note, or removes it when `text` is blank. Returns false and sets
    /// `error` when it could not be sent, so the editor stays open with the text.
    func setNote(_ text: String) async -> Bool {
        guard !isSavingNote, let ownerUserID, let coupleID, let gateway else { return false }
        let text = Self.cleanNote(text)
        isSavingNote = true
        defer { isSavingNote = false }
        let stamp = await writeStamp()
        guard self.ownerUserID == ownerUserID, self.coupleID == coupleID else { return false }
        let digest = text?.transcriptHash
        if pendingNote?.digest != digest || pendingNote?.purgeGeneration != stamp.generation {
            finishNote()
        }
        let attempt = pendingNote ?? NoteAttempt(
            operation: operationProvider.makeOperation(), digest: digest, purgeGeneration: stamp.generation
        )
        pendingNote = attempt
        do {
            let note = try await ContentRetryBatch.$current.withValue(attempt.sealed) {
                try await gateway.submitNote(text, owner: ownerUserID, couple: coupleID, operation: attempt.operation)
            }
            guard pendingNote?.operation == attempt.operation else { return false }
            finishNote()
            await save(stamp: stamp) { snapshot in
                snapshot.notes.removeAll { $0.userID == ownerUserID }
                if let note { snapshot.notes.append(note) }
            }
            return true
        } catch {
            guard pendingNote?.operation == attempt.operation else { return false }
            if error as? ContentProtectionError == .expired { finishNote() }
            #if DEBUG
            logger.error("Saving a note failed: \(error.logDescription)")
            #endif
            self.error = PaeoniaFailure(error) == .offline ? .noteOffline : .noteFailed
            return false
        }
    }

    /// Who started a write and which purge it saw, read before the server call.
    fileprivate struct WriteStamp {
        let ownerUserID: UUID?
        let coupleID: UUID?
        let generation: Int
    }

    private func writeStamp() async -> WriteStamp {
        WriteStamp(ownerUserID: ownerUserID, coupleID: coupleID, generation: await cache.purgeGeneration)
    }

    /// Writes a change this phone made into the cache, unless the account changed or a
    /// privacy purge ran since `stamp` was taken.
    /// Returns whether the phone saved it.
    @discardableResult
    private func save(stamp: WriteStamp, _ change: @escaping @Sendable (inout StoriesSnapshot) -> Void) async -> Bool {
        guard let owner = stamp.ownerUserID, owner == ownerUserID, stamp.coupleID == coupleID else { return false }
        guard await cache.update(ownerUserID: owner, ifGeneration: stamp.generation, change) else { return false }
        LocalStoreChanges.post(.stories, ownerUserID: owner)
        return true
    }

    nonisolated static func cleanNote(_ note: String) -> String? {
        let trimmed = StoryNote.capped(note.trimmingCharacters(in: .whitespacesAndNewlines))
        return trimmed.isEmpty ? nil : trimmed
    }

    nonisolated static func cleanCaption(_ caption: String) -> String? {
        let trimmed = Story.cappedCaption(caption.trimmingCharacters(in: .whitespacesAndNewlines))
        return trimmed.isEmpty ? nil : trimmed
    }
}

// MARK: - Posting and taking a post back

private extension StoriesViewModel {
    /// Saves the post in the queue. Returns false and sets `error` when the phone could not.
    func enqueue(
        _ payload: PostStoryOperationPayload,
        ownerUserID: UUID,
        privacy: LocalPrivacyWriteGuard.Token
    ) async -> Bool {
        do {
            try await pendingOperationStore.enqueue(payload.request(
                ownerUserID: ownerUserID, operation: operationProvider.makeOperation(), privacyToken: privacy
            ))
            return true
        } catch {
            #if DEBUG
            logger.error("Saving a story to send failed: \(error.logDescription)")
            #endif
            MemoryQueuedUploads.deleteFiles(of: [payload.upload])
            self.error = .postFailed
            return false
        }
    }

    /// The person sees their own photo or video from these copies, before and after it uploads.
    func cacheOwnCopy(of payload: PostStoryOperationPayload, authorID: UUID, videoGeneration: UInt64) async {
        let upload = payload.upload
        let context = MediaReadContext(.story, parentID: payload.storyID, authorID: authorID)
        switch upload.local {
        case let .photo(data, _, _):
            await imageCache?.cacheImageData(data, for: upload.mediaAssetID, context: context)
        case .video:
            if let file = upload.videoFileURL {
                await VideoFileCache.shared?.store(
                    file, for: upload.mediaAssetID, context: context, privacyGeneration: videoGeneration
                )
            }
        }
    }

    /// A post never tried leaves the queue with its files. One that was tried may be on the
    /// server already, so it is marked taken back, and its next try deletes the story.
    func takeBack(_ post: QueuedStoryPost, stamp: WriteStamp) async -> Bool {
        do {
            if try await pendingOperationStore.discardUnsent(clientOperationID: post.operation.operation.id) {
                MemoryQueuedUploads.deleteFiles(of: [post.payload.upload])
            } else {
                guard await save(stamp: stamp, { $0.takenBackPostIDs.insert(post.payload.storyID) }) else {
                    error = .deleteFailed
                    return false
                }
                // Stops a try that is sending now (`PostStoryPendingOperationHandler.isTakenBack`).
                LocalStoreChanges.post(.pendingOperations, ownerUserID: post.operation.ownerUserID)
                guard await deleteIfPosted(post, stamp: stamp) else {
                    error = .deleteFailed
                    return false
                }
                // One that iOS is sending has no try to stop. The next run stops the file.
                let sync = syncAfterLocalChange
                Task { await sync() }
            }
        } catch {
            self.error = .deleteFailed
            return false
        }
        let mediaAssetID = post.payload.upload.mediaAssetID
        await MemoryMediaImageService.shared?.evict(mediaAssetIDs: [mediaAssetID])
        await VideoFileCache.shared?.evict(mediaAssetIDs: [mediaAssetID])
        await reload()
        PaeoniaHaptics.destructiveActionConfirmed()
        return true
    }

    /// The post can finish just before its mark is saved. No try reads the mark after that, and it
    /// would only hide the story from its author, so delete the story here. Returns false when the
    /// partner still has it.
    private func deleteIfPosted(_ post: QueuedStoryPost, stamp: WriteStamp) async -> Bool {
        let (storyID, operationID) = (post.payload.storyID, post.operation.operation.id)
        // Also has a post the phone can't send right now, whose next try still reads the mark.
        let queued = try? await pendingOperationStore.operationsForMediaRetention(
            ownerUserID: post.operation.ownerUserID, kind: .postStory
        )
        if queued?.contains(where: { $0.operation.id == operationID && $0.status != .unconfirmed }) == true {
            return true
        }
        let isDeleted = (try? await gateway?.delete(id: storyID, operation: post.payload.deleteOperation)) != nil
        await save(stamp: stamp) { snapshot in
            if isDeleted {
                snapshot.stories.removeAll { $0.id == storyID }
                // The server may have refused the post instead, and the mark would hide that too.
                if snapshot.refusedPost?.storyID == storyID {
                    snapshot.refusedPost = nil
                    snapshot.unconfirmedPostID = nil
                }
            } else if queued != nil {
                // Shows the story again, so the person can delete it.
                snapshot.takenBackPostIDs.remove(storyID)
            }
        }
        return isDeleted
    }
}
