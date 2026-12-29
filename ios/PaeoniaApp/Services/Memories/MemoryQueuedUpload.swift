import Foundation
#if DEBUG
import OSLog
#endif

/// A photo or video of a memory saved on this phone, which the queued create or attach sends
/// before the memory names it. The asset id is chosen here, so the saved memory shows the
/// photo from the local caches before it uploads. The fixed operations make a retry pick up
/// the same upload instead of sending it twice.
nonisolated struct MemoryQueuedUpload: Codable, Equatable, Sendable {
    enum Local: Codable, Equatable, Sendable {
        /// A compressed photo, kept in the queued write.
        case photo(Data, mimeType: String, fileExtension: String)
        /// A prepared video, by its file name in `MemoryDraftMedia.videoDirectoryURL()`. A queued
        /// story keeps its video there too.
        case video(fileName: String)
    }

    let mediaAssetID: UUID
    let memoryMediaID: UUID
    let coupleID: UUID
    let local: Local
    let width: Int?
    let height: Int?
    let durationMs: Int?
    let accessibilityText: String
    let reserveOperation: SyncClientOperation
    let finalizeOperation: SyncClientOperation
    /// The moving part of a Live Photo, which uploads after the photo.
    var motion: Motion?

    /// A Live Photo's clip. It uploads as a video of its own, for the same memory item as its photo.
    nonisolated struct Motion: Codable, Equatable, Sendable {
        let mediaAssetID: UUID
        /// In `MemoryDraftMedia.videoDirectoryURL()`.
        let fileName: String
        let width: Int
        let height: Int
        let durationMs: Int
        let reserveOperation: SyncClientOperation
        let finalizeOperation: SyncClientOperation

        var fileURL: URL {
            MemoryDraftMedia.videoDirectoryURL().appendingPathComponent(fileName)
        }
    }

    var videoFileURL: URL? {
        guard case let .video(fileName) = local else { return nil }
        return MemoryDraftMedia.videoDirectoryURL().appendingPathComponent(fileName)
    }

    /// The clip the memory names. A clip whose file is gone from this phone never uploads, so the
    /// photo then saves still instead of the server refusing the whole memory.
    var motionAssetID: UUID? {
        guard let motion, FileManager.default.fileExists(atPath: motion.fileURL.path) else { return nil }
        return motion.mediaAssetID
    }

    var assetIDs: [UUID] { [mediaAssetID, motion?.mediaAssetID].compactMap(\.self) }

    /// Every file of this upload waiting on the phone, the video's or the Live Photo clip's.
    var fileURLs: [URL] {
        [videoFileURL, motion?.fileURL].compactMap(\.self)
    }

    var byteCount: Int64 {
        let photoBytes: Int64 = if case let .photo(data, _, _) = local { Int64(data.count) } else { 0 }
        return fileURLs.reduce(photoBytes) { total, url in
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber
            return total + (size?.int64Value ?? 0)
        }
    }
}

nonisolated enum MemoryQueuedUploads {
    #if DEBUG
    private static let logger = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "no.paeonia.app", category: "Memories"
    )
    #endif

    /// Sends each upload in order, as a memory photo unless `purpose` says otherwise. A video whose
    /// file is gone from this phone is skipped, since nothing can send it any more. Upload errors
    /// throw, so the queued write retries later. When iOS sends the files, every one of them starts
    /// before this throws `UploadUnderway`.
    static func send(
        _ uploads: [MemoryQueuedUpload],
        purpose: MemoryMediaPurpose = .photo,
        with uploader: (any MemoryMediaUploading)?
    ) async throws {
        guard !uploads.isEmpty else { return }
        guard let uploader else { throw MemoryQueuedUploadError.unavailable }
        var isUnderway = false
        for upload in uploads {
            do {
                try await send(upload, purpose: purpose, with: uploader)
            } catch is UploadUnderway { isUnderway = true }
            do {
                try await sendMotion(of: upload, with: uploader)
            } catch is UploadUnderway { isUnderway = true }
        }
        if isUnderway { throw UploadUnderway() }
    }

    private static func send(
        _ upload: MemoryQueuedUpload, purpose: MemoryMediaPurpose, with uploader: any MemoryMediaUploading
    ) async throws {
        guard let media = try uploadMedia(for: upload, purpose: purpose) else {
            #if DEBUG
            logger.error("A queued memory video is no longer on this phone")
            #endif
            return
        }
        _ = try await uploader.uploadMedia(
            media,
            memoryMediaID: upload.memoryMediaID,
            coupleID: upload.coupleID,
            reserveOperation: upload.reserveOperation,
            finalizeOperation: upload.finalizeOperation
        )
    }

    private static func sendMotion(
        of upload: MemoryQueuedUpload, with uploader: any MemoryMediaUploading
    ) async throws {
        guard let motion = upload.motion, upload.motionAssetID != nil else { return }
        _ = try await uploader.uploadMedia(
            motionMedia(for: motion, data: Data(contentsOf: motion.fileURL, options: .mappedIfSafe)),
            memoryMediaID: upload.memoryMediaID,
            coupleID: upload.coupleID,
            reserveOperation: motion.reserveOperation,
            finalizeOperation: motion.finalizeOperation
        )
    }

    /// Whether the server has taken in all of a memory's files. The first one missing says enough. They go in order,
    /// so that is most likely one of the last.
    static func haveArrived(
        _ uploads: [MemoryQueuedUpload], with uploader: (any MemoryMediaUploading)?
    ) async throws -> Bool {
        guard !uploads.isEmpty else { return true }
        guard let uploader else { throw MemoryQueuedUploadError.unavailable }
        for upload in uploads.reversed() {
            var files = [(media: try uploadMedia(for: upload, purpose: .photo, readsFile: false),
                          operation: upload.reserveOperation)]
            if let motion = upload.motion, upload.motionAssetID != nil {
                files.append((motionMedia(for: motion, data: Data()), motion.reserveOperation))
            }
            for case let (media?, operation) in files {
                do {
                    guard try await uploader.hasArrived(
                        media, memoryMediaID: upload.memoryMediaID, coupleID: upload.coupleID,
                        reserveOperation: operation
                    ) else { return false }
                } catch where MemoryRefusal(error) == .upload {
                    // The server had it, and has cleared it away.
                    return false
                }
            }
        }
        return true
    }

    private static func motionMedia(for motion: MemoryQueuedUpload.Motion, data: Data) -> MemoryUploadMedia {
        MemoryUploadMedia(
            data: data,
            purpose: .photo,
            mimeType: MediaUpload.videoMimeType,
            fileExtension: MediaUpload.videoFileExtension,
            width: motion.width,
            height: motion.height,
            durationMs: motion.durationMs,
            accessibilityText: "",
            mediaAssetID: motion.mediaAssetID
        )
    }

    /// A send that uploads grows its time limit with the bytes, so a long video can finish on a
    /// slow connection.
    static func timeLimit(for uploads: [MemoryQueuedUpload]) -> Duration? {
        guard !uploads.isEmpty else { return nil }
        return UploadTimeLimit.forUploading(uploads.reduce(0) { $0 + $1.byteCount })
    }

    /// Deletes the sent videos' files. The video cache already holds their copies.
    static func deleteFiles(of uploads: [MemoryQueuedUpload]) {
        for url in uploads.flatMap(\.fileURLs) {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// The queued uploads of a memory create or attach, or of a story post, for the handlers.
    static func uploads(in operation: PendingSyncOperationSnapshot) -> [MemoryQueuedUpload] {
        (try? readUploads(in: operation)) ?? []
    }

    /// The ones of a memory's write that the person has not removed, before or after they were in `removed`.
    static func uploads(
        in operation: PendingSyncOperationSnapshot, without removed: Set<UUID>
    ) -> [MemoryQueuedUpload] {
        guard let data = operation.requestData else { return [] }
        return switch operation.operationKind {
        case .createMemory:
            (try? JSONDecoder().decode(CreateMemoryOperationPayload.self, from: data).without(removed).uploads) ?? []
        case .attachMemoryMedia:
            (try? JSONDecoder().decode(AttachMemoryMediaOperationPayload.self, from: data).without(removed).uploads)
                ?? []
        default: []
        }
    }

    /// `uploads(in:)`, for the outgoing media sweep. Throws when the write can't be read, since it
    /// may need any file.
    static func readUploads(in operation: PendingSyncOperationSnapshot) throws -> [MemoryQueuedUpload] {
        guard let data = operation.requestData else { throw CocoaError(.fileReadCorruptFile) }
        let decoder = JSONDecoder()
        switch operation.operationKind {
        case .createMemory:
            return try decoder.decode(CreateMemoryOperationPayload.self, from: data).uploads
        case .attachMemoryMedia:
            return try decoder.decode(AttachMemoryMediaOperationPayload.self, from: data).uploads
        case .postStory:
            return [try decoder.decode(PostStoryOperationPayload.self, from: data).upload]
        default:
            return []
        }
    }

    private static func uploadMedia(
        for upload: MemoryQueuedUpload,
        purpose: MemoryMediaPurpose,
        readsFile: Bool = true
    ) throws -> MemoryUploadMedia? {
        let data: Data
        let mimeType: String
        let fileExtension: String
        switch upload.local {
        case let .photo(bytes, photoMimeType, photoFileExtension):
            (data, mimeType, fileExtension) = (bytes, photoMimeType, photoFileExtension)
        case .video where !readsFile:
            (data, mimeType, fileExtension) = (Data(), MediaUpload.videoMimeType, MediaUpload.videoFileExtension)
        case .video:
            guard let url = upload.videoFileURL, FileManager.default.fileExists(atPath: url.path) else { return nil }
            data = try Data(contentsOf: url, options: .mappedIfSafe)
            (mimeType, fileExtension) = (MediaUpload.videoMimeType, MediaUpload.videoFileExtension)
        }
        return MemoryUploadMedia(
            data: data,
            purpose: purpose,
            mimeType: mimeType,
            fileExtension: fileExtension,
            width: upload.width,
            height: upload.height,
            durationMs: upload.durationMs,
            accessibilityText: upload.accessibilityText,
            mediaAssetID: upload.mediaAssetID
        )
    }
}

nonisolated enum MemoryQueuedUploadError: Error {
    /// This build has no backend to upload to.
    case unavailable
}
