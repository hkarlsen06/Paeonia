import Foundation
// WidgetCenter is not marked Sendable, but reloading from the main actor is safe.
@preconcurrency import WidgetKit

/// The photo widget's server calls. Sends go straight to the server while the screen waits,
/// so a failed send keeps the photo on screen with a retry.
nonisolated protocol WidgetPhotoGatewaying: Sendable {
    func photos() async throws -> RemoteWidgetPhotos
    /// Uploads `photo` and puts it on the partner's widget. Returns its media asset id.
    func send(_ photo: CleanPhoto, coupleID: UUID, attempt: WidgetPhotoSendAttempt) async throws -> UUID
    func remove(operation: SyncClientOperation) async throws
}

nonisolated struct LiveWidgetPhotoGateway: WidgetPhotoGatewaying {
    let client: PaeoniaConvexClient

    func photos() async throws -> RemoteWidgetPhotos {
        try await client.query("widgetPhotos:get_widget_photos")
    }

    func send(_ photo: CleanPhoto, coupleID: UUID, attempt: WidgetPhotoSendAttempt) async throws -> UUID {
        let assetID = try await MediaUploader(client: client).upload(
            photo.jpeg,
            as: .widgetPhoto(parentID: attempt.parentID, coupleID: coupleID, width: photo.width, height: photo.height),
            reserveOperation: attempt.reserve,
            finalizeOperation: attempt.finalize
        )
        let _: SendResponse = try await client.mutation(
            "widgetPhotos:send_widget_photo",
            args: SendRequest(mediaAssetID: assetID, operation: ClientOperationFields(attempt.send))
        )
        return assetID
    }

    func remove(operation: SyncClientOperation) async throws {
        try await client.mutation("widgetPhotos:remove_widget_photo", args: ClientOperationFields(operation))
    }

    private struct SendRequest: Encodable {
        let mediaAssetID: UUID
        let operation: ClientOperationFields

        enum CodingKeys: String, CodingKey {
            case mediaAssetID = "p_media_asset_id"
        }

        func encode(to encoder: any Encoder) throws {
            var container = encoder.container(keyedBy: CodingKeys.self)
            try container.encode(mediaAssetID, forKey: .mediaAssetID)
            try operation.encode(to: encoder)
        }
    }

    private struct SendResponse: Decodable {
        let id: UUID
    }
}

nonisolated enum WidgetPhotoGatewayFactory {
    static func makeDefault() -> (any WidgetPhotoGatewaying)? {
        (try? PaeoniaConvexClientProvider.shared.client()).map(LiveWidgetPhotoGateway.init(client:))
    }
}

/// Asks WidgetKit to rebuild the photo widget, which fetches the partner's photo itself.
nonisolated enum WidgetPhotoWidgetReloader {
    static func reload() {
        Task { @MainActor in
            WidgetCenter.shared.reloadTimelines(ofKind: WidgetPhotoFiles.kind)
        }
    }
}
