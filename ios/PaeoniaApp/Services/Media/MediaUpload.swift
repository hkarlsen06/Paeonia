import Foundation

/// One file sent through `media:create_pending_media_upload`, the storage upload and
/// `media:finalize_media_upload`. The backend checks the parent kind, the purpose and
/// the media type together (`media.ts`).
nonisolated struct MediaUpload: Sendable, Equatable {
    /// `reserved_parent_kind`, such as `memory_media`.
    var parentKind: String
    /// `reserved_parent_id`: the row the file belongs to.
    var parentID: UUID
    /// `upload_purpose`, such as `memory_photo`.
    var purpose: String
    /// `media_type`: `image`, `video`, `voice` or `drawing_payload`.
    var mediaType: String
    var mimeType: String
    var fileExtension: String
    var coupleID: UUID?
    var pathContext: MediaUploadPathContext?
    var accessibilityText: String?
    var width: Int?
    var height: Int?
    var durationMs: Int?
    /// Offline memories and stories choose this id ahead of time. Other uploads reuse the reservation id.
    var mediaAssetID: UUID?
}

nonisolated extension MediaUpload {
    /// Every video is the mp4 that `VideoTranscoder` writes.
    static let videoMimeType = "video/mp4"
    static let videoFileExtension = "mp4"
    /// The server's limit for a video (`mediaByteLimit` in `backend/convex/lib/mediaAssets.ts`).
    static let maxVideoByteSize: Int64 = 83_886_080

    static func isVideo(mimeType: String) -> Bool {
        mimeType.lowercased().hasPrefix("video/")
    }

    /// The `.pkdrawing` of a widget drawing revision. The first day drawing uses it too,
    /// before the couple's canvas exists.
    static func widgetDrawing(
        revisionID: UUID,
        coupleID: UUID? = nil,
        pathContext: MediaUploadPathContext? = nil
    ) -> MediaUpload {
        MediaUpload(
            parentKind: "widget_drawing_revision",
            parentID: revisionID,
            purpose: "widget_drawing_payload",
            mediaType: "drawing_payload",
            mimeType: LiveWidgetCanvasGateway.payloadMimeType,
            fileExtension: LiveWidgetCanvasGateway.payloadFileExtension,
            coupleID: coupleID,
            pathContext: pathContext
        )
    }

    /// A photo for the partner's widget: a clean JPEG from `CleanPhotoJPEG`, so no place or
    /// camera details leave the phone. The parent id is the client's.
    static func widgetPhoto(parentID: UUID, coupleID: UUID, width: Int, height: Int) -> MediaUpload {
        MediaUpload(
            parentKind: "widget_photo",
            parentID: parentID,
            purpose: "widget_photo",
            mediaType: "image",
            mimeType: "image/jpeg",
            fileExtension: "jpg",
            coupleID: coupleID,
            width: width,
            height: height
        )
    }
}

/// Where the server files an upload whose parent alone does not say.
nonisolated enum MediaUploadPathContext: Sendable, Equatable, Encodable {
    case game(UUID)
    case widgetCanvas(UUID)
    /// The inviter's first drawing, kept with the draft before the couple exists.
    case firstDayDraft

    private enum CodingKeys: String, CodingKey {
        case gameID = "game_id"
        case canvasID = "canvas_id"
        case firstDayDraft = "first_day_draft"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case let .game(id): try container.encode(id, forKey: .gameID)
        case let .widgetCanvas(id): try container.encode(id, forKey: .canvasID)
        case .firstDayDraft: try container.encode(true, forKey: .firstDayDraft)
        }
    }
}

nonisolated enum MediaUploadError: Error, Equatable, Sendable {
    case reservationFailed
    case finalizeFailed
}

/// The reservation `media:create_pending_media_upload` returns. The app POSTs the
/// bytes to `uploadURL`, then passes the resulting storage id to
/// `media:finalize_media_upload` as `p_storage_id`.
nonisolated struct MediaUploadReservation: Decodable, Sendable, Equatable {
    let mediaAssetID: UUID
    let bucket: String
    let storagePath: String
    /// Nil when the reservation is already finalized, because its file needs no second upload.
    let uploadURL: URL?
    /// `finalized` when a replayed reservation's file is already uploaded and finalized.
    var uploadStatus: String?
    var context: MediaUploadContext?

    var isFinalized: Bool { uploadStatus == "finalized" }

    /// The URL to upload to, or `reservationFailed` for a finalized reservation.
    func requireUploadURL() throws -> URL {
        guard let uploadURL else { throw MediaUploadError.reservationFailed }
        return uploadURL
    }

    enum CodingKeys: String, CodingKey {
        case mediaAssetID = "media_asset_id"
        case bucket
        case storagePath = "storage_path"
        case uploadURL = "upload_url"
        case uploadStatus = "upload_status"
    }
}

nonisolated extension MediaUpload {
    var metadata: EncryptedMediaMetadata {
        EncryptedMediaMetadata(
            mimeType: mimeType, fileExtension: fileExtension, width: width, height: height, durationMs: durationMs
        )
    }

    func context(for operation: SyncClientOperation, encryption: PaeoniaEncryption) throws -> MediaUploadContext {
        let identity = try encryption.requireIdentity()
        let item = MediaFileIdentity(
            id: mediaAssetID ?? operation.id, ownerUserID: identity.userID, parentID: parentID,
            reserveOperationID: operation.id, purpose: purpose, mediaType: mediaType
        )
        if purpose == "profile_photo", parentID != identity.userID { throw ContentProtectionError.wrongContext }
        let context = MediaUploadContext(
            item: item, audience: try item.audience(personal: coupleID == nil), deviceID: identity.deviceID,
            coupleID: coupleID, epochID: coupleID == nil ? nil : identity.epochID
        )
        try context.validate(using: encryption)
        _ = try item.byteLimit()
        return context
    }
}
