import Foundation

/// What the send handlers read from either kind of queued chat message.
nonisolated protocol ChatMessagePayload {
    var subject: ThreadChatSubject { get }
    var coupleID: UUID { get }
    var body: String { get }
    var voice: ThreadChatVoicePayload? { get }
    var attachments: ThreadChatAttachmentsPayload? { get }
    var viewOnce: Bool { get }
}

extension CreateChatThreadPayload: ChatMessagePayload {}

extension SendChatMessagePayload: ChatMessagePayload {}

/// The uploads of a queued chat message: its photos, GIFs, videos and voice recording.
enum ThreadChatSendAttachments {
    enum Outcome {
        case ready(mediaAssetIDs: [UUID])
        /// An attachment's file is gone from this phone, so the message shows as not sent.
        case missingFile
        /// The person took the message back, and an upload never finished, so the server
        /// cannot have it. Its files and the cached copies of its finished uploads are gone.
        case takenBack
    }

    /// Returns the uploaded asset ids in the order picked. A taken-back message
    /// only replays its reservations, which send no bytes, so a big video that never got
    /// through does not start again. The fixed operations make a retry pick up the same
    /// uploads. Upload errors throw, so the operation retries later. A message that stops
    /// here drops the cached copies of its finished uploads, which nothing shows any more.
    static func upload(
        _ operation: PendingSyncOperationSnapshot,
        of payload: some ChatMessagePayload,
        with uploader: (any DailyAnswerMediaUploading)?,
        imageCache: (any DailyAnswerMediaImageCacheWriting)?,
        context: SyncContext
    ) async throws -> Outcome {
        try Task.checkCancellation()
        if await isTakenBack(operation, context: context) {
            let finished = try await finishedUploads(of: payload, with: uploader)
            // When every upload finished, the send goes and its delete follows it.
            let ids = finished.compactMap { $0 }
            await imageCache?.evict(mediaAssetIDs: ids)
            try Task.checkCancellation()
            if ids.count == finished.count { return .ready(mediaAssetIDs: ids) }
            ThreadChatMediaFiles.delete(payload.attachments?.pendingAttachments ?? [])
            return .takenBack
        }
        do {
            return .ready(mediaAssetIDs: try await uploadAll(
                of: payload, with: uploader, imageCache: imageCache, ownerID: operation.ownerUserID
            ))
        } catch is MissingFile {
            try Task.checkCancellation()
            await evictFinishedUploads(of: payload, with: uploader, from: imageCache)
            return .missingFile
        }
    }

    /// Drops the cached copies of the uploads that finished for a message that will not reach
    /// the partner. Sending it again uploads under new ids, so nothing shows these. Keeps them
    /// when the server cannot say which finished.
    static func evictFinishedUploads<Payload: ChatMessagePayload & Decodable>(
        of operation: PendingSyncOperationSnapshot,
        as _: Payload.Type,
        with uploader: (any DailyAnswerMediaUploading)?,
        from imageCache: (any DailyAnswerMediaImageCacheWriting)?
    ) async {
        guard let data = operation.requestData,
              let payload = try? JSONDecoder().decode(Payload.self, from: data)
        else { return }
        await evictFinishedUploads(of: payload, with: uploader, from: imageCache)
    }

    private static func evictFinishedUploads(
        of payload: some ChatMessagePayload,
        with uploader: (any DailyAnswerMediaUploading)?,
        from imageCache: (any DailyAnswerMediaImageCacheWriting)?
    ) async {
        guard let imageCache, let finished = try? await finishedUploads(of: payload, with: uploader) else { return }
        await imageCache.evict(mediaAssetIDs: finished.compactMap { $0 })
    }

    /// The person deleted the message after its send was tried (`DeleteChatMessagePayload.Target.sentBy`).
    static func isTakenBack(_ operation: PendingSyncOperationSnapshot, context: SyncContext) async -> Bool {
        let deletes = (try? await context.pendingOperationStore.inFlightOperations(
            ownerUserID: operation.ownerUserID,
            kind: .deleteThreadMessage
        )) ?? []
        return deletes.contains { delete in
            guard let data = delete.requestData,
                  let payload = try? JSONDecoder().decode(DeleteChatMessagePayload.self, from: data)
            else { return false }
            return payload.target == .sentBy(operationID: operation.operation.id)
        }
    }

    /// A send's time grows with the bytes it uploads, so a long video can finish on a slow
    /// connection.
    nonisolated static func timeLimit<Payload: ChatMessagePayload & Decodable>(
        of operation: PendingSyncOperationSnapshot,
        as _: Payload.Type
    ) -> Duration? {
        guard let data = operation.requestData,
              let payload = try? JSONDecoder().decode(Payload.self, from: data)
        else { return nil }
        var byteCount = Int64(payload.voice?.data.count ?? 0)
        for item in payload.attachments?.items ?? [] {
            switch item.local {
            case let .bytes(bytes):
                byteCount += Int64(bytes.count)
            case let .file(name):
                let path = ThreadChatMediaFiles.url(named: name).path
                byteCount += ((try? FileManager.default.attributesOfItem(atPath: path))?[.size] as? NSNumber)?
                    .int64Value ?? 0
            }
        }
        return UploadTimeLimit.forUploading(byteCount)
    }

    /// A sent GIF's or video's file goes once the send queue saved the send. The caches
    /// already hold their copies.
    nonisolated static func deleteFiles<Payload: ChatMessagePayload & Decodable>(
        of operation: PendingSyncOperationSnapshot,
        as _: Payload.Type
    ) {
        guard let data = operation.requestData,
              let payload = try? JSONDecoder().decode(Payload.self, from: data)
        else { return }
        ThreadChatMediaFiles.delete(payload.attachments?.pendingAttachments ?? [])
    }

    /// An attachment this phone no longer has, such as a video whose file was removed.
    private struct MissingFile: Error {}
}

private extension ThreadChatSendAttachments {
    static func uploadAll(
        of payload: some ChatMessagePayload,
        with uploader: (any DailyAnswerMediaUploading)?,
        imageCache: (any DailyAnswerMediaImageCacheWriting)?,
        ownerID: UUID
    ) async throws -> [UUID] {
        guard payload.voice != nil || payload.attachments != nil else { return [] }
        guard let uploader else { throw ThreadChatServiceError.unavailable }
        let generation = PaeoniaImageMemoryCache.generation
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: ownerID)
        var assetIDs: [UUID] = []
        if let attachments = payload.attachments {
            let cache = SentMediaCache(
                video: await VideoFileCache.shared?.privacyGeneration ?? 0, image: generation, token: token,
                context: .init(.chat, parentID: attachments.messageID, authorID: ownerID)
            )
            assetIDs = try await uploadAttachmentItems(
                attachments, coupleID: payload.coupleID, uploader: uploader,
                imageCache: imageCache, cache: payload.viewOnce ? nil : cache
            )
        }
        if let voice = payload.voice {
            try Task.checkCancellation()
            let assetID = try await uploader.uploadMedia(
                voiceMedia(voice),
                answerID: voice.messageID,
                coupleID: payload.coupleID,
                reserveOperation: voice.reserveOperation,
                finalizeOperation: voice.finalizeOperation
            )
            try Task.checkCancellation()
            if !payload.viewOnce, LocalPrivacyWriteGuard.shared.isCurrent(token) {
                await imageCache?.cacheImageData(
                    voice.data, for: assetID, context: .init(.voice, parentID: voice.messageID, authorID: ownerID),
                    generation: generation
                )
            }
            assetIDs.append(assetID)
        }
        try Task.checkCancellation()
        return assetIDs
    }

    /// Upload at most three files at once. Keep each item's original operations and position
    /// through a retry, even when a later upload finishes first.
    static func uploadAttachmentItems(
        _ attachments: ThreadChatAttachmentsPayload,
        coupleID: UUID,
        uploader: any DailyAnswerMediaUploading,
        imageCache: (any DailyAnswerMediaImageCacheWriting)?,
        cache: SentMediaCache?
    ) async throws -> [UUID] {
        let items = attachments.items
        var assetIDs = [UUID?](repeating: nil, count: items.count)
        try await withThrowingTaskGroup(of: (Int, UUID?).self) { group in
            var nextIndex = 0
            func enqueueNext() {
                guard nextIndex < items.count else { return }
                let index = nextIndex
                let item = items[index]
                nextIndex += 1
                group.addTask {
                    try Task.checkCancellation()
                    let media = try uploadMedia(for: item)
                    guard let assetID = try await start(item, media: media, of: attachments, coupleID, uploader) else {
                        return (index, nil)
                    }
                    try Task.checkCancellation()
                    if let cache {
                        await cacheSentCopy(of: item, media: media, as: assetID, imageCache: imageCache, cache: cache)
                    }
                    return (index, assetID)
                }
            }
            for _ in 0..<min(3, items.count) { enqueueNext() }
            for try await (index, assetID) in group {
                try Task.checkCancellation()
                assetIDs[index] = assetID
                enqueueNext()
            }
        }
        let arrived = assetIDs.compactMap { $0 }
        guard arrived.count == items.count else { throw UploadUnderway() }
        return arrived
    }

    /// Nil while iOS has the file. The rest of the message starts too then, so iOS has all of it when the app closes.
    private static func start(
        _ item: ThreadChatAttachmentsPayload.Item, media: DailyAnswerUploadMedia,
        of attachments: ThreadChatAttachmentsPayload, _ coupleID: UUID, _ uploader: any DailyAnswerMediaUploading
    ) async throws -> UUID? {
        do {
            return try await uploader.uploadMedia(
                media,
                answerID: attachments.messageID,
                coupleID: coupleID,
                reserveOperation: item.reserveOperation,
                finalizeOperation: item.finalizeOperation
            )
        } catch is UploadUnderway {
            return nil
        }
    }

    nonisolated struct SentMediaCache: Sendable {
        let video: UInt64
        let image: PurgeableImageCache.Generation
        let token: LocalPrivacyWriteGuard.Token
        let context: MediaReadContext
    }

    /// The sender's own copy then shows from this phone, with no download or flash when the
    /// server's copy of the message replaces the local one. A purge since the upload
    /// started keeps it out of every cache.
    static func cacheSentCopy(
        of item: ThreadChatAttachmentsPayload.Item,
        media: DailyAnswerUploadMedia,
        as assetID: UUID,
        imageCache: (any DailyAnswerMediaImageCacheWriting)?,
        cache: SentMediaCache
    ) async {
        let context = cache.context
        let videoCache = VideoFileCache.shared
        guard (await videoCache?.privacyGeneration ?? 0) == cache.video, !Task.isCancelled,
              LocalPrivacyWriteGuard.shared.isCurrent(cache.token) else { return }
        switch (item.kind, item.local) {
        case let (.video, .file(name)):
            await videoCache?.store(
                ThreadChatMediaFiles.url(named: name), for: assetID, context: context,
                privacyGeneration: cache.video
            )
            guard !Task.isCancelled else { return }
            await ThreadChatAttachmentLayout.cacheSentPoster(
                ofVideoNamed: name, for: assetID, context: context, generation: cache.image
            )
        case (.video, .bytes):
            // A video without a local file still downloads through the video cache.
            return
        case (.photo, _), (.gif, _):
            await imageCache?.cacheImageData(media.data, for: assetID, context: context, generation: cache.image)
            if !Task.isCancelled, item.kind == .photo, let key = context.cacheKey(for: assetID) {
                _ = await ThreadChatAttachmentLayout.decodeAndCache(
                    media.data, key: "chat-\(key.name)", generation: cache.image
                )
            }
        }
    }

    /// Replay reservations without sending bytes. Any later photo can already have a cached
    /// copy even if the first upload never finished. Voice starts only after all attachments.
    static func finishedUploads(
        of payload: some ChatMessagePayload,
        with uploader: (any DailyAnswerMediaUploading)?
    ) async throws -> [UUID?] {
        guard payload.voice != nil || payload.attachments != nil else { return [] }
        guard let uploader else { throw ThreadChatServiceError.unavailable }
        var assetIDs: [UUID?] = []
        if let attachments = payload.attachments {
            for item in attachments.items {
                try Task.checkCancellation()
                assetIDs.append(try await uploader.finishedUpload(
                    of: try uploadMedia(for: item, readsFile: false),
                    answerID: attachments.messageID,
                    coupleID: payload.coupleID,
                    reserveOperation: item.reserveOperation
                ))
            }
        }
        if let voice = payload.voice, !assetIDs.contains(nil) {
            try Task.checkCancellation()
            assetIDs.append(try await uploader.finishedUpload(
                of: voiceMedia(voice),
                answerID: voice.messageID,
                coupleID: payload.coupleID,
                reserveOperation: voice.reserveOperation
            ))
        }
        return assetIDs
    }

    nonisolated static func voiceMedia(_ voice: ThreadChatVoicePayload) -> DailyAnswerUploadMedia {
        DailyAnswerUploadMedia(
            data: voice.data,
            purpose: .voice,
            mimeType: ThreadChatVoiceRecording.mimeType,
            fileExtension: ThreadChatVoiceRecording.fileExtension,
            durationMs: voice.durationMs,
            accessibilityText: voice.transcript
        )
    }

    /// What the server is told about one attachment. A GIF's or a video's bytes are mapped
    /// from its file. With `readsFile` false they stay empty, for a reservation, which sends none.
    nonisolated static func uploadMedia(
        for item: ThreadChatAttachmentsPayload.Item,
        readsFile: Bool = true
    ) throws -> DailyAnswerUploadMedia {
        let data: Data
        switch (item.kind, item.local) {
        case let (.photo, .bytes(bytes)):
            data = bytes
        case let (.gif, .file(name)), let (.video, .file(name)):
            let url = ThreadChatMediaFiles.url(named: name)
            if !readsFile {
                data = Data()
            } else if FileManager.default.fileExists(atPath: url.path) {
                data = try Data(contentsOf: url, options: .mappedIfSafe)
            } else {
                throw MissingFile()
            }
        case (.photo, .file), (.gif, .bytes), (.video, .bytes):
            throw MissingFile()
        }
        let (mimeType, fileExtension) = switch item.kind {
        case .photo: ("image/jpeg", "jpg")
        case .gif: ("image/gif", "gif")
        case .video: (MediaUpload.videoMimeType, MediaUpload.videoFileExtension)
        }
        return DailyAnswerUploadMedia(
            data: data,
            purpose: .threadPhoto,
            mimeType: mimeType,
            fileExtension: fileExtension,
            width: item.width,
            height: item.height,
            durationMs: item.kind == .video ? item.durationMs ?? 0 : nil,
            accessibilityText: item.accessibilityText
        )
    }
}
