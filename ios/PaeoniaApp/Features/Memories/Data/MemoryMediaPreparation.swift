import Foundation

/// Gets the photos and videos of a memory save ready to queue. Each photo is compressed off
/// the main actor, and each item gets its ids here, so the photo or video goes into the local
/// caches under its asset id and the saved memory shows it before it uploads. The queued
/// create or attach uploads them (`MemoryQueuedUploads`), so a save works without a connection.
///
/// A pick keeps its ids when the person tries the save again, so a retry after a save that
/// partly went through does not queue the same photo twice.
final class MemoryMediaPreparation {
    struct Prepared {
        let snapshots: [MemoryMediaSnapshot]
        let uploads: [MemoryQueuedUpload]
    }

    private struct Key: Hashable {
        let draftMediaID: UUID
        let accessibilityText: String
    }

    private let imageCache: (any MemoryMediaImageCacheWriting)?
    private let operationProvider: any SyncClientOperationProviding
    private var prepared: [Key: MemoryQueuedUpload] = [:]

    init(imageCache: (any MemoryMediaImageCacheWriting)?, operationProvider: any SyncClientOperationProviding) {
        self.imageCache = imageCache
        self.operationProvider = operationProvider
    }

    /// Forgets the picks of a save that went through, or of the person who signed out.
    func reset() {
        prepared = [:]
    }

    /// Returns nil when a photo cannot be read, so nothing is saved without it, and when a purge
    /// has ended the save's `token`. No photo or video then goes into the caches it emptied.
    func prepare(
        _ media: [MemoryDraftMedia],
        coupleID: UUID,
        ownerUserID: UUID,
        startingSortOrder: Int,
        token: LocalPrivacyWriteGuard.Token
    ) async -> Prepared? {
        // Read before the caches are written, so a purge meanwhile keeps the videos out.
        let videoGeneration = await VideoFileCache.shared?.privacyGeneration ?? 0
        var snapshots: [MemoryMediaSnapshot] = []
        var uploads: [MemoryQueuedUpload] = []
        for (index, item) in media.enumerated() {
            let key = Key(draftMediaID: item.id, accessibilityText: item.accessibilityText)
            let upload: MemoryQueuedUpload
            if let earlier = prepared[key], earlier.coupleID == coupleID {
                upload = earlier
            } else {
                guard let made = await prepare(
                    item, coupleID: coupleID, ownerUserID: ownerUserID, videoGeneration: videoGeneration,
                    token: token
                ) else {
                    return nil
                }
                upload = made
                prepared[key] = made
            }
            uploads.append(upload)
            snapshots.append(MemoryMediaSnapshot(
                memoryMediaID: upload.memoryMediaID,
                mediaAssetID: upload.mediaAssetID,
                ownerUserID: ownerUserID,
                kind: item.video == nil ? .image : .video,
                durationMs: item.video?.durationMs,
                motionAssetID: upload.motion?.mediaAssetID,
                sortOrder: startingSortOrder + index,
                updatedAt: Date(),
                accessibilityText: item.accessibilityText
            ))
        }
        return Prepared(snapshots: snapshots, uploads: uploads)
    }

    private func prepare(
        _ item: MemoryDraftMedia, coupleID: UUID, ownerUserID: UUID, videoGeneration: UInt64,
        token: LocalPrivacyWriteGuard.Token
    ) async -> MemoryQueuedUpload? {
        let mediaAssetID = UUID()
        let memoryMediaID = UUID()
        let context = MediaReadContext(.memory, parentID: memoryMediaID, authorID: ownerUserID)
        let local: MemoryQueuedUpload.Local
        let size: (width: Int, height: Int)
        var motion: MemoryQueuedUpload.Motion?
        switch item.content {
        case let .photo(photo), let .livePhoto(photo, _):
            guard let compressed = await Self.compress(photo),
                  LocalPrivacyWriteGuard.shared.isCurrent(token) else { return nil }
            local = .photo(compressed.data, mimeType: compressed.mediaType, fileExtension: compressed.fileExtension)
            size = (compressed.width, compressed.height)
            await imageCache?.cacheImageData(compressed.data, for: mediaAssetID, context: context)
            if let clip = item.motion {
                motion = await prepareMotion(clip, context: context, videoGeneration: videoGeneration)
            }
        case .video(let video):
            guard LocalPrivacyWriteGuard.shared.isCurrent(token) else { return nil }
            local = .video(fileName: video.fileURL.lastPathComponent)
            size = (video.width, video.height)
            // The person plays their own copy, before and after it uploads.
            await VideoFileCache.shared?.store(
                video.fileURL, for: mediaAssetID, context: context, privacyGeneration: videoGeneration
            )
        }
        return MemoryQueuedUpload(
            mediaAssetID: mediaAssetID,
            memoryMediaID: memoryMediaID,
            coupleID: coupleID,
            local: local,
            width: size.width,
            height: size.height,
            durationMs: item.video?.durationMs,
            accessibilityText: item.accessibilityText,
            reserveOperation: operationProvider.makeOperation(),
            finalizeOperation: operationProvider.makeOperation(),
            motion: motion
        )
    }

    /// Puts a queued photo or video that gets a new id into the caches, so the memory shows it before it
    /// uploads.
    func cache(_ upload: MemoryQueuedUpload, ownerUserID: UUID, token: LocalPrivacyWriteGuard.Token) async {
        let videos = VideoFileCache.shared
        let generation = await videos?.privacyGeneration ?? 0
        guard LocalPrivacyWriteGuard.shared.isCurrent(token) else { return }
        let context = MediaReadContext(.memory, parentID: upload.memoryMediaID, authorID: ownerUserID)
        if case let .photo(data, _, _) = upload.local {
            await imageCache?.cacheImageData(data, for: upload.mediaAssetID, context: context)
        }
        if let file = upload.videoFileURL {
            await videos?.store(file, for: upload.mediaAssetID, context: context, privacyGeneration: generation)
        }
        if let motion = upload.motion {
            await videos?.store(
                motion.fileURL, for: motion.mediaAssetID, context: context, privacyGeneration: generation
            )
        }
    }

    private func prepareMotion(
        _ clip: PreparedVideo, context: MediaReadContext, videoGeneration: UInt64
    ) async -> MemoryQueuedUpload.Motion {
        let mediaAssetID = UUID()
        // The person plays their own copy, before and after it uploads.
        await VideoFileCache.shared?.store(
            clip.fileURL, for: mediaAssetID, context: context, privacyGeneration: videoGeneration
        )
        return MemoryQueuedUpload.Motion(
            mediaAssetID: mediaAssetID,
            fileName: clip.fileURL.lastPathComponent,
            width: clip.width,
            height: clip.height,
            durationMs: clip.durationMs,
            reserveOperation: operationProvider.makeOperation(),
            finalizeOperation: operationProvider.makeOperation()
        )
    }

    /// Compressing a full camera photo takes a noticeable moment, so it runs off the
    /// main actor and the save spinner keeps moving.
    @concurrent
    private nonisolated static func compress(_ photo: Data) async -> ImageCompressor.CompressedImage? {
        ImageCompressor.compress(photo)
    }
}
