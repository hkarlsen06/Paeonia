import Foundation

/// Canvas reference returned by `get_or_create_widget_canvas`.
nonisolated struct WidgetCanvasReference: Decodable, Sendable {
    let canvasID: UUID
    let coupleID: UUID
    let activeRevisionID: UUID?

    enum CodingKeys: String, CodingKey {
        case canvasID = "canvas_id"
        case coupleID = "couple_id"
        case activeRevisionID = "active_revision_id"
    }
}

/// Local publication state. The submit request seals the geometry and uses the encrypted file receipt.
/// `parentRevisionID` is mutable so a conflict retry can re-anchor to the new
/// active revision without rebuilding the whole submission.
nonisolated struct WidgetDrawingRevisionSubmission: Codable, Equatable, Sendable {
    let canvasID: UUID
    let payloadMediaAssetID: UUID
    var parentRevisionID: UUID?
    let payloadBytes: Int64
    let strokeCount: Int
    let pointCount: Int
    let bounds: WidgetDrawingBounds
    let sha256Hex: String
    let clientDecodeValidatedAt: Date
}

/// Inputs to finalize a reserved widget drawing upload.
nonisolated struct WidgetDrawingFinalizeInput: Sendable {
    let reservation: MediaUploadReservation
    /// Storage id returned by the upload, passed to finalize as `p_storage_id`.
    let storageID: String
    let revisionID: UUID
    let reservedByOperationID: UUID
    let byteSize: Int64
    let sha256Hex: String
}

/// Decrypted revision bounds. `canvasSide` lets the partner render
/// the preview at the same scale the author drew at.
nonisolated struct WidgetDrawingBounds: Codable, Equatable, Sendable {
    let x: Double
    let y: Double
    let width: Double
    let height: Double
    let canvasSide: Double
    var accessibilityText: String?
}

nonisolated extension WidgetDrawingBounds {
    /// The partner's phone chose `canvasSide`, and previews size their bitmap from it.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        x = try container.decode(Double.self, forKey: .x)
        y = try container.decode(Double.self, forKey: .y)
        width = try container.decode(Double.self, forKey: .width)
        height = try container.decode(Double.self, forKey: .height)
        canvasSide = WidgetCanvasSide.clamped(try container.decode(Double.self, forKey: .canvasSide))
        accessibilityText = try container.decodeIfPresent(String.self, forKey: .accessibilityText)
    }
}

nonisolated struct WidgetDrawingRevisionResult: Decodable, Sendable {
    let revisionID: UUID
    let activeRevisionID: UUID?

    enum CodingKeys: String, CodingKey {
        case revisionID = "revision_id"
        case activeRevisionID = "active_revision_id"
    }
}

/// The couple's current canvas state as read by `get_widget_canvas`. The active
/// revision fields are nil when there is no visible drawing yet.
nonisolated struct WidgetCanvasState: Decodable, Sendable {
    let canvasID: UUID
    let activeRevisionID: UUID?
    let activeRevisionAuthorUserID: UUID?
    let payloadMediaAssetID: UUID?
    let bounds: WidgetDrawingBounds?
    let revisionCreatedAt: Date?
    var descriptionVersion: Int64?
    var coupleID: UUID?
    /// Set locally when an otherwise valid earlier drawing needs a key we no longer have.
    var unreadable: Bool?

    enum CodingKeys: String, CodingKey {
        case canvasID = "canvas_id"
        case activeRevisionID = "active_revision_id"
        case activeRevisionAuthorUserID = "active_revision_author_user_id"
        case payloadMediaAssetID = "payload_media_asset_id"
        case bounds
        case revisionCreatedAt = "revision_created_at"
        case descriptionVersion = "revision_description_version"
        case coupleID = "couple_id"
        case unreadable
    }
}

enum WidgetCanvasGatewayError: Error, Equatable {
    case emptyResponse
    /// The canvas advanced (the partner saved) before our submit landed.
    case parentRevisionConflict
}

/// Typed wrapper over the widget canvas calls and the media upload.
nonisolated protocol WidgetCanvasGateway: Sendable {
    func getOrCreateCanvas() async throws -> WidgetCanvasReference

    func reserveDrawingUpload(
        coupleID: UUID,
        canvasID: UUID,
        revisionID: UUID,
        operation: WidgetCanvasClientOperation
    ) async throws -> MediaUploadReservation

    /// Uploads the payload bytes and returns the storage id for finalize.
    func uploadPayload(reservation: MediaUploadReservation, data: Data) async throws -> String

    func finalizeDrawingUpload(
        _ input: WidgetDrawingFinalizeInput,
        operation: WidgetCanvasClientOperation
    ) async throws

    func submitRevision(
        _ submission: WidgetDrawingRevisionSubmission,
        operation: WidgetCanvasClientOperation
    ) async throws -> WidgetDrawingRevisionResult

    /// Reads the couple's current canvas + active revision. Returns nil when no
    /// canvas exists yet.
    func getCanvasState() async throws -> WidgetCanvasState?

    /// Authenticates the file and its descriptor before exposing drawing bytes.
    func downloadPayload(
        _ drawing: WidgetDrawingReference, using downloader: any WidgetPayloadDownloading
    ) async throws -> Data?

    /// A newest-first page of the canvas's revisions. Pass the last row's
    /// `createdAt`/`revisionID` as the cursor to load the next, older page.
    func listRevisions(
        canvasID: UUID,
        limit: Int,
        createdBefore: Date?,
        createdBeforeRevisionID: UUID?
    ) async throws -> [WidgetDrawingRevisionSummary]
}

actor LiveWidgetCanvasGateway: WidgetCanvasGateway {
    nonisolated static let payloadMimeType = "application/octet-stream"
    nonisolated static let payloadFileExtension = "pkdrawing"
    nonisolated static let rendererVersion = "1"
    nonisolated static let validationVersion = "1"
    nonisolated static let signedURLExpiresInSeconds = 900

    // Internal (not private) so the history-gateway extension in another file
    // can issue its own call.
    let client: PaeoniaConvexClient

    init(client: PaeoniaConvexClient) {
        self.client = client
    }

    func getOrCreateCanvas() async throws -> WidgetCanvasReference {
        let rows: [WidgetCanvasReference] = try await client.mutation(
            "widget:get_or_create_widget_canvas",
            args: GetOrCreateWidgetCanvasRequest()
        )
        guard let canvas = rows.first else {
            throw WidgetCanvasGatewayError.emptyResponse
        }
        return canvas
    }

    func reserveDrawingUpload(
        coupleID: UUID,
        canvasID: UUID,
        revisionID: UUID,
        operation: WidgetCanvasClientOperation
    ) async throws -> MediaUploadReservation {
        try await MediaUploader(client: client).reserve(
            .widgetDrawing(revisionID: revisionID, coupleID: coupleID, pathContext: .widgetCanvas(canvasID)),
            operation: operation, replacing: PaeoniaEncryption.retryAfterRotation
        )
    }

    func uploadPayload(reservation: MediaUploadReservation, data: Data) async throws -> String {
        try await MediaUploader(client: client).uploadDrawing(data, reservation: reservation)
    }

    func finalizeDrawingUpload(
        _ input: WidgetDrawingFinalizeInput,
        operation: WidgetCanvasClientOperation
    ) async throws {
        try await MediaUploader(client: client).finalizeDrawing(input, operation: operation)
    }

    func submitRevision(
        _ submission: WidgetDrawingRevisionSubmission,
        operation: WidgetCanvasClientOperation
    ) async throws -> WidgetDrawingRevisionResult {
        do {
            let rows: [WidgetDrawingRevisionResult] = try await client.mutation(
                "widget:submit_widget_drawing_revision",
                args: ProtectedWidgetDrawingRequest(
                    submission: submission, operation: operation, encryption: client.encryption
                )
            )
            guard let result = rows.first else {
                throw WidgetCanvasGatewayError.emptyResponse
            }
            return result
        } catch where Self.isParentRevisionConflict(error) {
            throw WidgetCanvasGatewayError.parentRevisionConflict
        }
    }

    func getCanvasState() async throws -> WidgetCanvasState? {
        let rows: [WidgetCanvasState] = try await client.query(
            "widget:get_widget_canvas",
            args: GetOrCreateWidgetCanvasRequest()
        )
        return rows.first
    }

    func downloadPayload(
        _ drawing: WidgetDrawingReference, using downloader: any WidgetPayloadDownloading
    ) async throws -> Data? {
        let link = try await MediaLinkPacing.shared.run { [client] in
            try await client.authorizedMedia(
                for: drawing.mediaAssetID,
                use: .widgetDrawing(drawing),
                expiresInSeconds: Self.signedURLExpiresInSeconds
            )
        }
        guard let link else { return nil }
        return try await link.open(downloader.download(from: link.url))
    }

    private static func isParentRevisionConflict(_ error: any Error) -> Bool {
        let description = String(describing: error)
        return description.contains("parent revision conflict") || description.contains("40001")
    }
}

// MARK: - Request payloads

nonisolated private struct GetOrCreateWidgetCanvasRequest: Encodable {
    let coupleID: UUID? = nil

    enum CodingKeys: String, CodingKey {
        case coupleID = "p_couple_id"
    }
}
