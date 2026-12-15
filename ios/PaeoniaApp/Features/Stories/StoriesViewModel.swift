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
/// A push asked to open one story. Each request is its own value, so asking for the same story twice
/// opens it twice.
struct StoryOpenRequest: Equatable {
    let id = UUID()
    let storyID: UUID
    let showsReplies: Bool
}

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
    /// Home asks the strip to open the composer, as if the plus on your avatar was tapped.
    /// The strip clears it once the composer is open.
    private(set) var isComposerRequested = false
    /// A post the server refused for good. Home offers to try it again until the person does.
    private(set) var refusedPostID: UUID?
    /// What the composer opens with, taken once by `takeComposerDraft`.
    @ObservationIgnored private var composerDraft: StoryDraft?
    /// `stories` holds this person's cached stories, so an empty list means there are none.
    private(set) var hasLoaded = false

    @ObservationIgnored private let cache: any StoriesCaching
    /// Nil when the server client can't be set up (previews), so deleting and notes report a failure.
    @ObservationIgnored private let gateway: (any StoriesGateway)?
    @ObservationIgnored private let pendingOperationStore: any PendingSyncOperationPersisting
    @ObservationIgnored private let imageCache: (any MemoryMediaImageCacheWriting)?
    @ObservationIgnored private let operationProvider: any SyncClientOperationProviding
    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var ownerUserID: UUID?
    @ObservationIgnored private var coupleID: UUID?
    @ObservationIgnored private var syncAfterLocalChange: @MainActor () async -> Void = {}
    /// Drops a reload that finished after a newer one started or the account changed.
    @ObservationIgnored private var reloadGeneration = 0
    #if DEBUG
    @ObservationIgnored private let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app",
        category: "Stories"
    )
    #endif

    private static let hasPostedKey = "stories.hasPosted"

    init(
        cache: (any StoriesCaching)? = nil,
        gateway: (any StoriesGateway)? = nil,
        pendingOperationStore: (any PendingSyncOperationPersisting)? = nil,
        imageCache: (any MemoryMediaImageCacheWriting)? = MemoryMediaImageDiskCache(),
        operationProvider: (any SyncClientOperationProviding)? = nil,
        defaults: UserDefaults = .standard
    ) {
        self.cache = cache ?? FileStoriesCache.shared
        self.gateway = gateway ?? (try? LiveStoriesGateway.live())
        self.pendingOperationStore = pendingOperationStore
            ?? SwiftDataPendingSyncOperationRepository(container: PaeoniaLocalStore.shared.container)
        self.imageCache = imageCache
        self.operationProvider = operationProvider ?? SyncClientOperationFactory.shared
        self.defaults = defaults
    }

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

    func requestComposer() {
        isComposerRequested = true
    }

    func consumeComposerRequest() {
        isComposerRequested = false
    }

    func takeComposerDraft() -> StoryDraft? {
        defer { composerDraft = nil }
        return composerDraft
    }

    /// Opens the composer with the refused post's photo or video and words, so nothing has to
    /// be taken again. The post leaves the cache, and the composer holds it from here.
    func retryRefusedPost() async {
        guard let ownerUserID else { return }
        let stamp = await writeStamp()
        guard let refused = await cache.snapshot(ownerUserID: ownerUserID).refusedPost else { return }
        await save(stamp: stamp) { $0.refusedPost = nil }
        refusedPostID = nil
        guard let draft = refused.draft else {
            error = .videoUnreadable
            return
        }
        composerDraft = draft
        requestComposer()
    }

    /// False until this person has shared a story, so the composer explains how stories work once.
    var hasPostedBefore: Bool {
        defaults.bool(forKey: Self.hasPostedKey)
    }

    func configure(ownerUserID: UUID?, coupleID: UUID?) async {
        if self.ownerUserID != ownerUserID || self.coupleID != coupleID {
            replies.clearForPrivacy()
        }
        if self.ownerUserID != ownerUserID {
            stories = []
            notes = []
            refusedPostID = nil
            composerDraft = nil
            hasLoaded = false
        }
        self.ownerUserID = ownerUserID
        self.coupleID = coupleID
        await reload()
    }

    func updateCoupleID(_ coupleID: UUID?) {
        if self.coupleID != coupleID { replies.clearForPrivacy() }
        self.coupleID = coupleID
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
        let cached = await cache.snapshot(ownerUserID: ownerUserID)
        let queued = await queuedPosts(ownerUserID: ownerUserID).map(\.payload)
        guard generation == reloadGeneration, self.ownerUserID == ownerUserID else { return }
        stories = StoryTimeline.shown(cached, queued: queued, author: ownerUserID)
        notes = cached.notes
        hasLoaded = true
        refusedPostID = cached.refusedPost?.storyID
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
        // Read before the caches are written, so a purge meanwhile keeps the video out.
        let videoGeneration = await VideoFileCache.shared?.privacyGeneration ?? 0
        let mediaAssetID = UUID()
        guard let prepared = await StoryQueuedMedia.prepare(media, mediaAssetID: mediaAssetID) else {
            error = media.isVideo ? .videoUnreadable : .photoUnreadable
            return false
        }
        let payload = makePayload(
            prepared, mediaAssetID: mediaAssetID, coupleID: coupleID,
            caption: caption, accessibilityText: accessibilityText
        )
        guard await enqueue(payload, ownerUserID: ownerUserID, privacy: privacy) else { return false }
        await cacheOwnCopy(of: payload.upload, videoGeneration: videoGeneration)
        defaults.set(true, forKey: Self.hasPostedKey)
        await reload()
        // Its own task, so closing the composer doesn't cancel the send.
        let sync = syncAfterLocalChange
        Task { await sync() }
        return true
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
            if let post = queued.compactMap(QueuedPost.init).first(where: { $0.payload.storyID == story.id }) {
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
            logger.error("Deleting a story failed: \(String(describing: error))")
            #endif
            self.error = PaeoniaFailure(error) == .offline ? .deleteOffline : .deleteFailed
            return false
        }
    }

    /// Marks the partner's story as opened. The ring updates at once. A failed send undoes
    /// the mark, so the ring stays bright and the next open tries again.
    func markSeen(_ story: Story) {
        guard story.authorUserID != ownerUserID, story.seenAt == nil, let gateway else { return }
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

    /// Reuses the same client operation when retrying an identical note text after a
    /// dropped response, so retries stay idempotent on flaky connections.
    @ObservationIgnored private var pendingNoteOperation: (text: String?, operation: SyncClientOperation)?

    /// Sets this person's note, or removes it when `text` is blank. Returns false and sets
    /// `error` when it could not be sent, so the editor stays open with the text.
    func setNote(_ text: String) async -> Bool {
        guard !isSavingNote, let ownerUserID, let gateway else { return false }
        let text = Self.cleanNote(text)
        let operation: SyncClientOperation
        if let pending = pendingNoteOperation, pending.text == text {
            operation = pending.operation
        } else {
            let fresh = operationProvider.makeOperation()
            pendingNoteOperation = (text, fresh)
            operation = fresh
        }
        isSavingNote = true
        defer { isSavingNote = false }
        let stamp = await writeStamp()
        do {
            let note = try await gateway.setNote(text, operation: operation)
            pendingNoteOperation = nil
            await save(stamp: stamp) { snapshot in
                snapshot.notes.removeAll { $0.userID == ownerUserID }
                if let note { snapshot.notes.append(note) }
            }
            return true
        } catch {
            #if DEBUG
            logger.error("Saving a note failed: \(String(describing: error))")
            #endif
            self.error = PaeoniaFailure(error) == .offline ? .noteOffline : .noteFailed
            return false
        }
    }

    /// Who started a write and which purge it saw, read before the server call.
    fileprivate struct WriteStamp {
        let ownerUserID: UUID?
        let generation: Int
    }

    private func writeStamp() async -> WriteStamp {
        WriteStamp(ownerUserID: ownerUserID, generation: await cache.purgeGeneration)
    }

    /// Writes a change this phone made into the cache, unless the account changed or a
    /// privacy purge ran since `stamp` was taken.
    private func save(stamp: WriteStamp, _ change: @escaping @Sendable (inout StoriesSnapshot) -> Void) async {
        guard let owner = stamp.ownerUserID, owner == ownerUserID else { return }
        guard await cache.update(ownerUserID: owner, ifGeneration: stamp.generation, change) else { return }
        LocalStoreChanges.post(.stories, ownerUserID: owner)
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
    /// The story's one upload, with every id and operation picked here, so each try sends the
    /// same story.
    func makePayload(
        _ prepared: StoryQueuedMedia,
        mediaAssetID: UUID,
        coupleID: UUID,
        caption: String,
        accessibilityText: String
    ) -> PostStoryOperationPayload {
        let storyID = UUID()
        return PostStoryOperationPayload(
            storyID: storyID,
            caption: Self.cleanCaption(caption),
            upload: MemoryQueuedUpload(
                mediaAssetID: mediaAssetID,
                memoryMediaID: storyID,
                coupleID: coupleID,
                local: prepared.local,
                width: prepared.width,
                height: prepared.height,
                durationMs: prepared.durationMs,
                accessibilityText: accessibilityText,
                reserveOperation: operationProvider.makeOperation(),
                finalizeOperation: operationProvider.makeOperation()
            ),
            createdAt: Date(),
            deleteOperation: operationProvider.makeOperation()
        )
    }

    /// Saves the post in the queue. Returns false and sets `error` when the phone could not.
    func enqueue(
        _ payload: PostStoryOperationPayload,
        ownerUserID: UUID,
        privacy: LocalPrivacyWriteGuard.Token
    ) async -> Bool {
        do {
            try await pendingOperationStore.enqueue(PendingSyncOperationRequest(
                ownerUserID: ownerUserID,
                operation: operationProvider.makeOperation(),
                operationKind: .postStory,
                idempotencyScope: "story:\(payload.storyID.uuidString.lowercased())",
                requestData: try JSONEncoder().encode(payload),
                privacyToken: privacy
            ))
            return true
        } catch {
            #if DEBUG
            logger.error("Saving a story to send failed: \(String(describing: error))")
            #endif
            MemoryQueuedUploads.deleteFiles(of: [payload.upload])
            self.error = .postFailed
            return false
        }
    }

    /// The person sees their own photo or video from these copies, before and after it uploads.
    func cacheOwnCopy(of upload: MemoryQueuedUpload, videoGeneration: UInt64) async {
        switch upload.local {
        case let .photo(data, _, _):
            await imageCache?.cacheImageData(data, for: upload.mediaAssetID)
        case .video:
            if let file = upload.videoFileURL {
                await VideoFileCache.shared?.store(file, for: upload.mediaAssetID, privacyGeneration: videoGeneration)
            }
        }
    }

    /// A queued post and its payload.
    struct QueuedPost {
        let operation: PendingSyncOperationSnapshot
        let payload: PostStoryOperationPayload

        init?(_ operation: PendingSyncOperationSnapshot) {
            guard let payload = PostStoryOperationPayload.decoded(from: operation) else { return nil }
            self.operation = operation
            self.payload = payload
        }
    }

    func queuedPosts(ownerUserID: UUID) async -> [QueuedPost] {
        let operations = (try? await pendingOperationStore.inFlightOperations(
            ownerUserID: ownerUserID, kind: .postStory
        )) ?? []
        return operations.compactMap(QueuedPost.init)
    }

    /// A post never tried leaves the queue with its files. One that was tried may be on the
    /// server already, so it is marked taken back, and its next try deletes the story.
    func takeBack(_ post: QueuedPost, stamp: WriteStamp) async -> Bool {
        do {
            if try await pendingOperationStore.discardUnsent(clientOperationID: post.operation.operation.id) {
                MemoryQueuedUploads.deleteFiles(of: [post.payload.upload])
            } else {
                await save(stamp: stamp) { $0.takenBackPostIDs.insert(post.payload.storyID) }
                // Stops a try that is sending now (`PostStoryPendingOperationHandler.isTakenBack`).
                LocalStoreChanges.post(.pendingOperations, ownerUserID: post.operation.ownerUserID)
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
}

/// A story to post again, as the composer shows it.
nonisolated struct StoryDraft: Sendable {
    let media: StoryPostMedia
    let caption: String
    let accessibilityText: String
}

/// What a story shares: a photo as it was taken or picked, or a video the composer prepared.
nonisolated enum StoryPostMedia: Equatable, Sendable {
    case photo(Data)
    case video(PreparedVideo)

    var isVideo: Bool {
        if case .video = self { true } else { false }
    }
}

nonisolated enum StoriesError: Equatable, Sendable {
    case postFailed
    case photoUnreadable
    case videoUnreadable
    case deleteOffline
    case deleteFailed
    case noteOffline
    case noteFailed

    var message: String {
        switch self {
        case .postFailed:
            String(localized: .storiesErrorPostFailed)
        case .photoUnreadable:
            String(localized: .storiesErrorPhotoUnreadable)
        case .videoUnreadable:
            String(localized: .mediaVideoPrepareFailed)
        case .deleteOffline:
            String(localized: .storiesErrorDeleteOffline)
        case .deleteFailed:
            String(localized: .storiesErrorDeleteFailed)
        case .noteOffline:
            String(localized: .storiesErrorNoteOffline)
        case .noteFailed:
            String(localized: .storiesErrorNoteFailed)
        }
    }
}
