import Foundation

/// One photo `widgetPhotos:get_widget_photos` returns.
nonisolated struct RemoteWidgetPhoto: Codable, Equatable, Sendable {
    let id: UUID
    let mediaAssetID: UUID
    let width: Int
    let height: Int
    let sentAt: Date
    /// What this person calls the sender, decided by the server (their nickname for the partner).
    let senderName: String?

    enum CodingKeys: String, CodingKey {
        case id
        case mediaAssetID = "media_asset_id"
        case width
        case height
        case sentAt = "sent_at"
        case senderName = "sender_name"
    }
}

/// The photo on this person's widget, from the partner, and the one they put on the partner's.
nonisolated struct RemoteWidgetPhotos: Codable, Equatable, Sendable {
    var fromPartner: RemoteWidgetPhoto?
    var fromMe: RemoteWidgetPhoto?

    enum CodingKeys: String, CodingKey {
        case fromPartner = "from_partner"
        case fromMe = "from_me"
    }
}

/// The ids one send uses. A retry passes the same attempt, so the server returns the upload and
/// the send it already has instead of making them again.
nonisolated struct WidgetPhotoSendAttempt: Equatable, Sendable {
    let parentID: UUID
    let reserve: SyncClientOperation
    let finalize: SyncClientOperation
    let send: SyncClientOperation

    @MainActor
    static func make(operations: any SyncClientOperationProviding = SyncClientOperationFactory.shared) -> Self {
        Self(
            parentID: UUID(),
            reserve: operations.makeOperation(),
            finalize: operations.makeOperation(),
            send: operations.makeOperation()
        )
    }
}
