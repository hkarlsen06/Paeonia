import Foundation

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
        let media: StoryPostMedia
        switch upload.local {
        case let .photo(data, _, _):
            media = .photo(data)
        case .video:
            guard let url = upload.videoFileURL,
                  let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
            else { return nil }
            media = .video(PreparedVideo(
                fileURL: url, width: upload.width ?? 0, height: upload.height ?? 0,
                durationMs: upload.durationMs ?? 0, byteSize: size.int64Value
            ))
        }
        return StoryDraft(media: media, caption: caption ?? "", accessibilityText: upload.accessibilityText)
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
        // Read before the server call, so an answer after a privacy purge writes nothing.
        let generation = await cache.purgeGeneration
        if await isTakenBack(payload, ownerUserID: owner) {
            return try await deleteTakenBack(payload, ownerUserID: owner, generation: generation)
        }
        if let file = payload.upload.videoFileURL, !FileManager.default.fileExists(atPath: file.path) {
            await recordRefusal(payload, ownerUserID: owner, generation: generation)
            return .terminalFailure("The story's video is no longer on this phone")
        }
        do {
            try await MemoryQueuedUploads.send([payload.upload], purpose: .story, with: uploader)
            let story = try await gateway.post(
                id: payload.storyID,
                mediaAssetID: payload.upload.mediaAssetID,
                caption: payload.caption,
                operation: operation.operation
            )
            if await isTakenBack(payload, ownerUserID: owner) {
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
            await recordRefusal(payload, ownerUserID: owner, generation: generation)
            return .terminalFailure(error.description)
        }
    }

    func isTakenBack(_ operation: PendingSyncOperationSnapshot, context _: SyncContext) async -> Bool {
        guard let payload = PostStoryOperationPayload.decoded(from: operation) else { return false }
        return await isTakenBack(payload, ownerUserID: operation.ownerUserID)
    }

    // swiftlint:disable:next async_without_await
    func didRecordSuccess(of operation: PendingSyncOperationSnapshot) async {
        MemoryQueuedUploads.deleteFiles(of: MemoryQueuedUploads.uploads(in: operation))
    }

    nonisolated func timeLimit(for operation: PendingSyncOperationSnapshot) -> Duration? {
        MemoryQueuedUploads.timeLimit(for: MemoryQueuedUploads.uploads(in: operation))
    }

    /// `23514`: the server will never take this story, such as a video that is too long.
    nonisolated static func isPermanentRefusal(_ error: PaeoniaConvexError) -> Bool {
        guard case let .server(code, _) = error else { return false }
        return code == "23514"
    }

    private func isTakenBack(_ payload: PostStoryOperationPayload, ownerUserID: UUID) async -> Bool {
        await cache.snapshot(ownerUserID: ownerUserID).takenBackPostIDs.contains(payload.storyID)
    }

    private func deleteTakenBack(
        _ payload: PostStoryOperationPayload,
        ownerUserID: UUID,
        generation: Int
    ) async throws -> PendingSyncOperationSendResult {
        try await gateway.delete(id: payload.storyID, operation: payload.deleteOperation)
        await apply(ownerUserID: ownerUserID, generation: generation) { snapshot in
            snapshot.takenBackPostIDs.remove(payload.storyID)
            snapshot.stories.removeAll { $0.id == payload.storyID }
        }
        return .succeeded
    }

    /// Keeps the refused post, with its files, for the composer. Only the newest is kept.
    private func recordRefusal(_ payload: PostStoryOperationPayload, ownerUserID: UUID, generation: Int) async {
        let earlier = await cache.snapshot(ownerUserID: ownerUserID).refusedPost
        if let earlier, earlier.storyID != payload.storyID {
            MemoryQueuedUploads.deleteFiles(of: [earlier.upload])
        }
        await apply(ownerUserID: ownerUserID, generation: generation) { $0.refusedPost = payload }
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
