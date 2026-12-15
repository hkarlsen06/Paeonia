import Foundation

// The app injects its client, background activity and renderer. The proof
// injects its own clients and decodes just the fields under test.
@MainActor final class BackgroundTaskToken {
    init(name: String) {}
    func end() {}
}

nonisolated struct PaeoniaConvexClientProvider {
    static let shared = Self()
    func isSignedIn() async -> Bool { true }
    func client() throws -> PaeoniaConvexClient { throw URLError(.notConnectedToInternet) }
}

// The live gateway also supports answering a restore request.
nonisolated struct RemoteRestoreRequest {
    let inviteID: UUID
    let partnerUserID: UUID
}

nonisolated enum LiveWidgetCanvasGateway {
    static let payloadMimeType = "application/octet-stream"
    static let payloadFileExtension = "pkdrawing"
}

nonisolated struct Story: Decodable {
    let id: UUID
    let caption: String?
    let accessibilityText: String?
    let mediaAssetID: UUID
    enum CodingKeys: String, CodingKey {
        case id, caption
        case accessibilityText = "accessibility_text"
        case mediaAssetID = "media_asset_id"
    }
}

nonisolated struct StoryNote: Decodable {
    let text: String
    let createdAt: Date
    let userID: UUID
    enum CodingKeys: String, CodingKey {
        case text
        case createdAt = "created_at"
        case userID = "user_id"
    }
}

nonisolated struct Stories: Decodable {
    let notes: [StoryNote]
    let stories: [Story]
}

nonisolated struct WidgetDrawingFinalizeInput: Sendable {
    let reservation: MediaUploadReservation
    let storageID: String
    let revisionID: UUID
    let reservedByOperationID: UUID
}

nonisolated enum MemoryMediaKind: Sendable { case image, video, voice }
nonisolated struct MemoryMediaSnapshot: Sendable {
    let memoryMediaID: UUID
    let mediaAssetID: UUID
    let ownerUserID: UUID
    let kind: MemoryMediaKind
    let durationMs: Int?
    let sortOrder: Int
    let updatedAt: Date
    let accessibilityText: String?
}
