import Foundation

nonisolated enum MemoryMediaPurpose: String, Codable, Sendable, Equatable {
    case photo = "memory_photo"
    case voice = "voice_note"
    /// A story photo. It goes through the same upload as a memory photo.
    case story = "story_photo"
    /// A Guess my spot photo, stripped of its metadata before upload.
    case guessMySpot = "guess_my_spot_photo"
    /// The photo in a letter. Only the author reads it until the partner opens the letter.
    case letter = "letter_image"

    /// A memory's or a story's file is a video when its MIME type says so.
    func mediaType(for mimeType: String) -> String {
        switch self {
        case .photo, .story:
            MediaUpload.isVideo(mimeType: mimeType) ? "video" : "image"
        case .guessMySpot, .letter:
            "image"
        case .voice:
            "voice"
        }
    }

    /// What the upload is reserved for. A story photo belongs to its story, a letter's
    /// photo to its letter, and a Guess my spot photo to its round.
    var reservedParentKind: String {
        switch self {
        case .photo, .voice:
            "memory_media"
        case .story:
            "story"
        case .guessMySpot:
            "guess_my_spot_round"
        case .letter:
            "letter"
        }
    }
}

nonisolated struct MemoryUploadMedia: Sendable, Equatable {
    let data: Data
    let purpose: MemoryMediaPurpose
    let mimeType: String
    let fileExtension: String
    let width: Int?
    let height: Int?
    let durationMs: Int?
    let accessibilityText: String?
    /// The id the asset gets. Nil uses the stable reservation operation id.
    let mediaAssetID: UUID?

    init(
        data: Data,
        purpose: MemoryMediaPurpose,
        mimeType: String,
        fileExtension: String,
        width: Int? = nil,
        height: Int? = nil,
        durationMs: Int? = nil,
        accessibilityText: String? = nil,
        mediaAssetID: UUID? = nil
    ) {
        self.data = data
        self.purpose = purpose
        self.mimeType = mimeType
        self.fileExtension = fileExtension
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.accessibilityText = accessibilityText
        self.mediaAssetID = mediaAssetID
    }
}

nonisolated struct MemoryMediaUploadResult: Equatable, Sendable {
    let memoryMediaID: UUID
    let mediaAssetID: UUID
}

nonisolated protocol MemoryMediaUploading: Sendable {
    func uploadMedia(
        _ media: MemoryUploadMedia,
        memoryMediaID: UUID,
        coupleID: UUID,
        reserveOperation: SyncClientOperation,
        finalizeOperation: SyncClientOperation
    ) async throws -> MemoryMediaUploadResult

    /// Whether the server has taken the file in. Sends no bytes, and needs none in `media`.
    func hasArrived(
        _ media: MemoryUploadMedia, memoryMediaID: UUID, coupleID: UUID, reserveOperation: SyncClientOperation
    ) async throws -> Bool
}

nonisolated extension MemoryMediaUploading {
    /// One that can't tell never makes anybody think that a file is missing.
    func hasArrived(
        _: MemoryUploadMedia, memoryMediaID _: UUID, coupleID _: UUID, reserveOperation _: SyncClientOperation
    ) async throws -> Bool { true } // swiftlint:disable:this async_without_await
}

nonisolated struct LiveMemoryMediaUploadService: MemoryMediaUploading {
    private let uploader: MediaUploader
    private let isSignedIn: PaeoniaSignedInCheck

    init(
        client: PaeoniaConvexClient, store: EncryptedMediaUploadStore = .shared,
        isSignedIn: @escaping PaeoniaSignedInCheck = PaeoniaSignedIn.live
    ) {
        uploader = MediaUploader(client: client, store: store)
        self.isSignedIn = isSignedIn
    }

    static func live() throws -> LiveMemoryMediaUploadService {
        LiveMemoryMediaUploadService(client: try PaeoniaConvexClientProvider.shared.client())
    }

    func uploadMedia(
        _ media: MemoryUploadMedia,
        memoryMediaID: UUID,
        coupleID: UUID,
        reserveOperation: SyncClientOperation,
        finalizeOperation: SyncClientOperation
    ) async throws -> MemoryMediaUploadResult {
        try await PaeoniaSignedIn.require(isSignedIn)
        let mediaAssetID = try await uploader.upload(
            media.data,
            as: upload(media, memoryMediaID: memoryMediaID, coupleID: coupleID),
            reserveOperation: reserveOperation,
            finalizeOperation: finalizeOperation
        )
        return MemoryMediaUploadResult(memoryMediaID: memoryMediaID, mediaAssetID: mediaAssetID)
    }

    /// Repeats the reservation, which the server answers from its record of the first one.
    func hasArrived(
        _ media: MemoryUploadMedia, memoryMediaID: UUID, coupleID: UUID, reserveOperation: SyncClientOperation
    ) async throws -> Bool {
        try await PaeoniaSignedIn.require(isSignedIn)
        return try await uploader.reserve(
            upload(media, memoryMediaID: memoryMediaID, coupleID: coupleID), operation: reserveOperation
        ).isFinalized
    }

    private func upload(_ media: MemoryUploadMedia, memoryMediaID: UUID, coupleID: UUID) -> MediaUpload {
        MediaUpload(
            parentKind: media.purpose.reservedParentKind,
            parentID: memoryMediaID,
            purpose: media.purpose.rawValue,
            mediaType: media.purpose.mediaType(for: media.mimeType),
            mimeType: media.mimeType,
            fileExtension: media.fileExtension,
            coupleID: coupleID,
            accessibilityText: media.accessibilityText,
            width: media.width,
            height: media.height,
            durationMs: media.durationMs,
            mediaAssetID: media.mediaAssetID
        )
    }
}
