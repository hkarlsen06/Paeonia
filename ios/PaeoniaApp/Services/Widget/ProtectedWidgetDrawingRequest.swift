import CoreGraphics
import Foundation

/// Publish the same authenticated ciphertext receipt with both a private first-day
/// drawing and a shared revision. None of the local drawing's hash or counts go on the wire.
nonisolated struct ProtectedWidgetDrawingRequest: Encodable {
    private let canvasID: UUID?
    private let parentRevisionID: UUID?
    private let media: EncryptedMediaReference
    private let bounds: SealedWidgetBounds
    private let validatedAt: Date
    private let operation: SyncClientOperation

    init(
        submission: WidgetDrawingRevisionSubmission, operation: SyncClientOperation, encryption: PaeoniaEncryption
    ) async throws {
        let bounds = submission.bounds
        let geometry = WidgetDrawingGeometry(
            x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height, canvasSide: bounds.canvasSide,
            strokeCount: submission.strokeCount, pointCount: submission.pointCount
        )
        try await self.init(
            canvasID: submission.canvasID, parentRevisionID: submission.parentRevisionID,
            mediaAssetID: submission.payloadMediaAssetID, geometry: geometry, description: bounds.accessibilityText,
            validatedAt: submission.clientDecodeValidatedAt, operation: operation, encryption: encryption
        )
    }

    init(
        payload: WidgetDrawingUploadPayload, mediaAssetID: UUID, operation: SyncClientOperation,
        encryption: PaeoniaEncryption
    ) async throws {
        let geometry = WidgetDrawingGeometry(
            x: Double(payload.bounds.origin.x), y: Double(payload.bounds.origin.y),
            width: Double(payload.bounds.width), height: Double(payload.bounds.height),
            canvasSide: Double(payload.canvasSide), strokeCount: payload.strokeCount, pointCount: payload.pointCount
        )
        try await self.init(
            canvasID: nil, parentRevisionID: nil, mediaAssetID: mediaAssetID,
            geometry: geometry, description: payload.accessibilityText, validatedAt: operation.localCreatedAt,
            operation: operation, encryption: encryption
        )
    }

    private init(
        canvasID: UUID?, parentRevisionID: UUID?, mediaAssetID: UUID, geometry: WidgetDrawingGeometry,
        description: String?, validatedAt: Date, operation: SyncClientOperation, encryption: PaeoniaEncryption
    ) async throws {
        let media = try await EncryptedMediaUploadStore.shared.widgetReference(
            mediaAssetID: mediaAssetID, encryption: encryption
        )
        let personal = canvasID == nil
        guard try encryption.inspect(media.encryptedDescriptor).binding.audience == (personal ? .personal : .shared)
        else { throw ContentProtectionError.wrongContext }
        self.media = media
        self.canvasID = canvasID
        self.parentRevisionID = parentRevisionID
        self.validatedAt = validatedAt
        self.operation = operation
        bounds = try SealedWidgetBounds.seal(
            geometry, description: description, scope: .init(
                mediaID: mediaAssetID, revisionID: media.item.parentID,
                author: media.item.ownerUserID, personal: personal
            ),
            operation: operation.id, encryption: encryption
        )
    }

    enum CodingKeys: String, CodingKey {
        case canvasID = "p_canvas_id"
        case parentRevisionID = "p_parent_revision_id"
        case payloadMediaAssetID = "p_payload_media_asset_id"
        case payloadBytes = "p_payload_bytes"
        case uncompressedBytes = "p_uncompressed_bytes"
        case compression = "p_compression"
        case bounds = "p_bounds"
        case sha256Hex = "p_sha256_hex"
        case validatedAt = "p_client_decode_validated_at"
        case rendererVersion = "p_client_renderer_version"
        case validationVersion = "p_client_validation_version"
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        if let canvasID {
            try container.encode(canvasID, forKey: .canvasID)
            try container.encode(parentRevisionID, forKey: .parentRevisionID)
        }
        try container.encode(media.item.id, forKey: .payloadMediaAssetID)
        try container.encode(media.byteSize, forKey: .payloadBytes)
        try container.encode(media.byteSize, forKey: .uncompressedBytes)
        try container.encode("none", forKey: .compression)
        try container.encode(bounds, forKey: .bounds)
        try container.encode(media.sha256, forKey: .sha256Hex)
        try container.encode(validatedAt, forKey: .validatedAt)
        try container.encode(LiveWidgetCanvasGateway.rendererVersion, forKey: .rendererVersion)
        try container.encode(LiveWidgetCanvasGateway.validationVersion, forKey: .validationVersion)
        try ClientOperationFields(operation).encode(to: encoder)
    }
}
