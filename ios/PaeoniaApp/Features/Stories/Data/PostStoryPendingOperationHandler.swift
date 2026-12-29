import Foundation

/// A story to post again, as the composer shows it.
nonisolated struct StoryDraft: Sendable {
    let media: StoryPostMedia
    let caption: String
    let accessibilityText: String

    /// A delayed receipt can delete the outbox file while this editor is still open.
    /// Give the editor its own file in the directory it clears when dismissed.
    @concurrent
    func copyForComposer(in directory: URL) async throws -> StoryDraft {
        guard case let .video(video) = media else { return self }
        try VideoPreparation.createOutgoingDirectory(directory)
        let copy = directory.appendingPathComponent(UUID().uuidString + "." + MediaUpload.videoFileExtension)
        try FileManager.default.copyItem(at: video.fileURL, to: copy)
        return StoryDraft(
            media: .video(PreparedVideo(
                fileURL: copy, width: video.width, height: video.height,
                durationMs: video.durationMs, byteSize: video.byteSize
            )),
            caption: caption, accessibilityText: accessibilityText
        )
    }
}

/// What a story shares: a photo as it was taken or picked, or a video the composer prepared.
nonisolated enum StoryPostMedia: Equatable, Sendable {
    case photo(Data)
    case video(PreparedVideo)

    var isVideo: Bool {
        if case .video = self { true } else { false }
    }
}

/// A queued post and its payload.
nonisolated struct QueuedStoryPost {
    let operation: PendingSyncOperationSnapshot
    let payload: PostStoryOperationPayload

    init?(_ operation: PendingSyncOperationSnapshot) {
        guard let payload = PostStoryOperationPayload.decoded(from: operation),
              payload.matches(operation) else { return nil }
        self.operation = operation
        self.payload = payload
    }

    static func visible(
        in store: any PendingSyncOperationPersisting, owner: UUID, couple: UUID?
    ) async -> [PostStoryOperationPayload] {
        guard let couple else { return [] }
        let operations = (try? await store.inFlightOperations(ownerUserID: owner, kind: .postStory)) ?? []
        return operations.compactMap { operation in
            guard operation.ownerUserID == owner, let queued = QueuedStoryPost(operation),
                  queued.payload.upload.coupleID == couple else { return nil }
            return queued.payload
        }
    }
}

/// A story shared on this phone, queued until the server has it. It holds the compressed photo
/// or names the video's file (`MemoryQueuedUpload`), with the ids and operations picked when the
/// person shared it, so every try sends the same story. Home and the archive build the sending
/// story from it.
nonisolated struct PostStoryOperationPayload: Codable, Equatable, Sendable {
    let storyID: UUID
    let caption: String?
    /// Its parent id is the story's id, which the server checks.
    let upload: MemoryQueuedUpload
    /// When the person shared it, until the server's time replaces it.
    let createdAt: Date
    /// Deletes the story in place of the post once the person took the post back.
    let deleteOperation: SyncClientOperation

    func request(
        ownerUserID: UUID, operation: SyncClientOperation, privacyToken: LocalPrivacyWriteGuard.Token
    ) throws -> PendingSyncOperationRequest {
        PendingSyncOperationRequest(
            ownerUserID: ownerUserID,
            operation: operation,
            operationKind: .postStory,
            idempotencyScope: "story:\(storyID.uuidString.lowercased())",
            requestData: try JSONEncoder().encode(self),
            privacyToken: privacyToken,
            coupleID: upload.coupleID
        )
    }

    /// The person sees their own photo or video from these copies, before and after it uploads.
    func cacheOwnCopy(
        in imageCache: (any MemoryMediaImageCacheWriting)?, authorID: UUID, videoGeneration: UInt64
    ) async {
        let context = MediaReadContext(.story, parentID: storyID, authorID: authorID)
        switch upload.local {
        case let .photo(data, _, _):
            await imageCache?.cacheImageData(data, for: upload.mediaAssetID, context: context)
        case .video:
            if let file = upload.videoFileURL {
                await VideoFileCache.shared?.store(
                    file, for: upload.mediaAssetID, context: context, privacyGeneration: videoGeneration)
            }
        }
    }

    func sendingStory(by author: UUID) -> Story {
        let isVideo = if case .video = upload.local { true } else { false }
        return Story(
            id: storyID,
            authorUserID: author,
            mediaAssetID: upload.mediaAssetID,
            caption: caption,
            accessibilityText: upload.accessibilityText.isEmpty ? nil : upload.accessibilityText,
            createdAt: createdAt,
            seenAt: nil,
            mediaType: isVideo ? .video : .image,
            width: upload.width,
            height: upload.height,
            durationMs: upload.durationMs,
            isSending: true
        )
    }

    /// What the composer opens with to try a refused post again. Nil when its video is gone.
    var draft: StoryDraft? {
        guard hasOwnMedia else { return nil }
        let media: StoryPostMedia
        switch upload.local {
        case let .photo(data, _, _):
            guard !data.isEmpty else { return nil }
            media = .photo(data)
        case .video:
            guard let url = upload.videoFileURL,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
                  attributes[.type] as? FileAttributeType == .typeRegular,
                  let size = attributes[.size] as? NSNumber, size.int64Value > 0,
                  FileManager.default.isReadableFile(atPath: url.path)
            else { return nil }
            media = .video(PreparedVideo(
                fileURL: url, width: upload.width ?? 0, height: upload.height ?? 0,
                durationMs: upload.durationMs ?? 0, byteSize: size.int64Value
            ))
        }
        return StoryDraft(media: media, caption: caption ?? "", accessibilityText: upload.accessibilityText)
    }

    private var hasOwnMedia: Bool {
        guard upload.memoryMediaID == storyID, upload.motion == nil else { return false }
        guard case let .video(fileName) = upload.local else { return true }
        return fileName == "\(upload.mediaAssetID.uuidString.lowercased()).\(MediaUpload.videoFileExtension)"
    }

    func matches(_ operation: PendingSyncOperationSnapshot) -> Bool {
        hasOwnMedia && operation.operationKind == .postStory &&
            operation.idempotencyScope == "story:\(storyID.uuidString.lowercased())" &&
            (operation.coupleID == nil || operation.coupleID == upload.coupleID)
    }

    func matches(_ operation: PendingSyncOperationSnapshot, session: SyncSession) -> Bool {
        guard session.userID == operation.ownerUserID, matches(operation) else { return false }
        guard let couple = session.relationshipCoupleID else { return session.activeCoupleID == nil }
        return couple == session.activeCoupleID && couple == upload.coupleID
    }

    static func decoded(from operation: PendingSyncOperationSnapshot) -> Self? {
        operation.requestData.flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }
}

/// A story's photo compressed, or its video copied into the queue's folder, because the composer
/// deletes its own files when it closes. On APFS the copy is a clone.
nonisolated struct StoryQueuedMedia: Sendable {
    let local: MemoryQueuedUpload.Local
    let width: Int
    let height: Int
    let durationMs: Int?

    /// Compressing a full camera photo takes a noticeable moment, so it runs off the main actor
    /// and the post spinner keeps moving. Nil when the photo or video can't be read.
    @concurrent
    static func prepare(_ media: StoryPostMedia, mediaAssetID: UUID) async -> Self? {
        switch media {
        case let .photo(photo):
            guard let compressed = ImageCompressor.compress(photo) else { return nil }
            return StoryQueuedMedia(
                local: .photo(compressed.data, mimeType: compressed.mediaType, fileExtension: compressed.fileExtension),
                width: compressed.width,
                height: compressed.height,
                durationMs: nil
            )
        case let .video(video):
            let directory = MemoryDraftMedia.videoDirectoryURL()
            let fileName = "\(mediaAssetID.uuidString.lowercased()).\(MediaUpload.videoFileExtension)"
            do {
                try VideoPreparation.createOutgoingDirectory(directory)
                try FileManager.default.copyItem(at: video.fileURL, to: directory.appendingPathComponent(fileName))
            } catch {
                return nil
            }
            return StoryQueuedMedia(
                local: .video(fileName: fileName),
                width: video.width,
                height: video.height,
                durationMs: video.durationMs
            )
        }
    }

    /// The story's one upload, with every id and operation picked here, so each try sends the
    /// same story.
    @MainActor
    func makePayload(
        using operationProvider: any SyncClientOperationProviding,
        mediaAssetID: UUID,
        coupleID: UUID,
        caption: String,
        accessibilityText: String
    ) -> PostStoryOperationPayload {
        let storyID = UUID()
        return PostStoryOperationPayload(
            storyID: storyID,
            caption: StoriesViewModel.cleanCaption(caption),
            upload: MemoryQueuedUpload(
                mediaAssetID: mediaAssetID,
                memoryMediaID: storyID,
                coupleID: coupleID,
                local: local,
                width: width,
                height: height,
                durationMs: durationMs,
                accessibilityText: accessibilityText,
                reserveOperation: operationProvider.makeOperation(),
                finalizeOperation: operationProvider.makeOperation()
            ),
            createdAt: Date(),
            deleteOperation: operationProvider.makeOperation()
        )
    }
}

/// Sends a queued story: its photo or video first, then the story. The server's story goes into
/// the cache before the write leaves the queue, so it never drops out of Home in between.
///
/// A refusal a retry can't fix drops the write and keeps the post in the cache, so the person
/// hears that it did not go and can try again from the composer. Every other failure keeps
/// retrying. A post the person took back after it was tried may be on the server already, so it
/// deletes the story instead. Sending the delete from here keeps it after every try of the post.
struct PostStoryPendingOperationHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .postStory

    private let gateway: any StoriesGateway
    private let uploader: (any MemoryMediaUploading)?
    private let cache: any StoriesCaching

    init(gateway: any StoriesGateway, uploader: (any MemoryMediaUploading)?, cache: any StoriesCaching) {
        self.gateway = gateway
        self.uploader = uploader
        self.cache = cache
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let data = operation.requestData else {
            return .terminalFailure("Missing story payload")
        }
        let payload = try JSONDecoder().decodeQueuedPayload(PostStoryOperationPayload.self, from: data)
        let owner = operation.ownerUserID
        guard payload.matches(operation, session: context.session) else { throw DeliveryUnconfirmed() }
        // Read before the server call, so an answer after a privacy purge writes nothing.
        let generation = await cache.purgeGeneration
        if try await isTakenBack(payload, ownerUserID: owner) {
            return try await deleteTakenBack(payload, ownerUserID: owner, generation: generation)
        }
        guard payload.draft != nil else { throw DeliveryUnconfirmed() }
        do {
            try await MemoryQueuedUploads.send([payload.upload], purpose: .story, with: uploader)
            let story = try await gateway.post(
                id: payload.storyID,
                mediaAssetID: payload.upload.mediaAssetID,
                caption: payload.caption,
                operation: operation.operation
            )
            if try await isTakenBack(payload, ownerUserID: owner) {
                return try await deleteTakenBack(payload, ownerUserID: owner, generation: generation)
            }
            if let story {
                await apply(ownerUserID: owner, generation: generation) { snapshot in
                    snapshot.stories.removeAll { $0.id == story.id }
                    snapshot.stories.append(story)
                    snapshot.stories.sort { $0.createdAt > $1.createdAt }
                }
            }
            return .succeeded
        } catch let error as PaeoniaConvexError where Self.isPermanentRefusal(error) {
            guard await cache.keepRefusedPost(payload, ownerUserID: owner, ifGeneration: generation) else {
                throw DeliveryUnconfirmed()
            }
            LocalStoreChanges.post(.stories, ownerUserID: owner)
            return .terminalFailure(error.description)
        }
    }

    nonisolated var sendsFilesInBackground: Bool { true }

    /// The server puts stories in the order they arrive.
    func waitsForEarlierWrite(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async throws -> Bool {
        let store = context.pendingOperationStore
        let stories = try await store.inFlightOperations(ownerUserID: operation.ownerUserID, kind: .postStory)
        guard let earlier = stories.first(where: { $0.goes(before: operation) }) else { return false }
        try await store.hurry(earlier)
        return true
    }

    func isTakenBack(_ operation: PendingSyncOperationSnapshot, context _: SyncContext) async -> Bool {
        guard let payload = PostStoryOperationPayload.decoded(from: operation) else { return false }
        return (try? await isTakenBack(payload, ownerUserID: operation.ownerUserID)) == true
    }

    func onlyDeletes(_ operation: PendingSyncOperationSnapshot, context _: SyncContext) async throws -> Bool {
        guard let payload = PostStoryOperationPayload.decoded(from: operation) else { return false }
        return try await isTakenBack(payload, ownerUserID: operation.ownerUserID)
    }

    func recoverUnconfirmed(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        await keep(operation, context: context) {
            await cache.keepUnconfirmedPost($0, ownerUserID: $1, ifGeneration: $2)
        }
    }

    /// The photo or video never got there, so the person hears that the story did not go.
    func recoverUnsent(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        await keep(operation, context: context) {
            await cache.keepRefusedPost($0, ownerUserID: $1, ifGeneration: $2)
        }
    }

    private func keep(
        _ operation: PendingSyncOperationSnapshot, context: SyncContext,
        with hold: (PostStoryOperationPayload, UUID, Int) async -> Bool
    ) async -> Bool {
        let owner = operation.ownerUserID
        guard !Task.isCancelled, context.session.activeCoupleID != nil,
              let post = PostStoryOperationPayload.decoded(from: operation),
              post.matches(operation, session: context.session) else { return false }
        let generation = await cache.purgeGeneration
        guard await hold(post, owner, generation) else { return false }
        LocalStoreChanges.post(.stories, ownerUserID: owner)
        return true
    }

    func reconcile(
        _: OperationAcknowledgment, for operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        guard let payload = PostStoryOperationPayload.decoded(from: operation) else {
            throw PendingSyncOperationPayloadError()
        }
        guard payload.matches(operation, session: context.session) else { throw DeliveryUnconfirmed() }
        let generation = await cache.purgeGeneration
        if try await isTakenBack(payload, ownerUserID: operation.ownerUserID) {
            return try await deleteTakenBack(payload, ownerUserID: operation.ownerUserID, generation: generation)
        }
        return .succeeded
    }

    func didRecordSuccess(of operation: PendingSyncOperationSnapshot) async {
        guard let queued = QueuedStoryPost(operation) else { return }
        await forgetTakenBack(queued.payload, ownerUserID: operation.ownerUserID)
        guard let file = queued.payload.upload.videoFileURL else { return }
        let retained = await cache.snapshot(ownerUserID: operation.ownerUserID).refusedPost
        guard retained?.upload.videoFileURL != file else { return }
        MemoryQueuedUploads.deleteFiles(of: [queued.payload.upload])
    }

    nonisolated func timeLimit(for operation: PendingSyncOperationSnapshot) -> Duration? {
        MemoryQueuedUploads.timeLimit(for: MemoryQueuedUploads.uploads(in: operation))
    }

    /// `23514`: the server will never take this story, such as a video that is too long.
    nonisolated static func isPermanentRefusal(_ error: PaeoniaConvexError) -> Bool {
        guard case let .server(code, _) = error else { return false }
        return code == "23514"
    }

    /// Throws when the phone can't read the mark now, so a deleted story is never posted on a guess.
    private func isTakenBack(_ payload: PostStoryOperationPayload, ownerUserID: UUID) async throws -> Bool {
        try await cache.savedSnapshot(ownerUserID: ownerUserID).takenBackPostIDs.contains(payload.storyID)
    }

    /// The outbox has recorded the delete, so no later try can post the story again and its mark
    /// can go. A person can also delete the story just as its post succeeds, too late for `send`
    /// to see, so ask the server to delete it here too, which does nothing the second time. If
    /// that fails, the story shows again and they can delete it from there.
    private func forgetTakenBack(_ payload: PostStoryOperationPayload, ownerUserID: UUID) async {
        let generation = await cache.purgeGeneration
        let snapshot = await cache.snapshot(ownerUserID: ownerUserID)
        guard snapshot.takenBackPostIDs.contains(payload.storyID) else { return }
        let isDeleted = (try? await gateway.delete(id: payload.storyID, operation: payload.deleteOperation)) != nil
        await apply(ownerUserID: ownerUserID, generation: generation) { snapshot in
            snapshot.takenBackPostIDs.remove(payload.storyID)
            if isDeleted { snapshot.stories.removeAll { $0.id == payload.storyID } }
        }
    }

    private func deleteTakenBack(
        _ payload: PostStoryOperationPayload,
        ownerUserID: UUID,
        generation: Int
    ) async throws -> PendingSyncOperationSendResult {
        try await gateway.delete(id: payload.storyID, operation: payload.deleteOperation)
        // The mark stays until the outbox has recorded this (`didRecordSuccess`). The server keeps
        // no trace of a story it never had, so a retry without the mark would post it.
        await apply(ownerUserID: ownerUserID, generation: generation) { snapshot in
            snapshot.stories.removeAll { $0.id == payload.storyID }
        }
        return .succeeded
    }

    private func apply(
        ownerUserID: UUID,
        generation: Int,
        _ change: @escaping @Sendable (inout StoriesSnapshot) -> Void
    ) async {
        guard await cache.update(ownerUserID: ownerUserID, ifGeneration: generation, change) else { return }
        LocalStoreChanges.post(.stories, ownerUserID: ownerUserID)
    }
}
