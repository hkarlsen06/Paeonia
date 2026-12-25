import Foundation

/// The story backend functions (`backend/convex/stories.ts`). A post goes through the queue
/// (`PostStoryPendingOperationHandler`), which uploads the photo or video first.
nonisolated protocol StoriesGateway: Sendable {
    /// Posts the story with its uploaded photo or video. Returns the story as stored, or nil when
    /// it was deleted before a retry of the same post arrived.
    func post(id: UUID, mediaAssetID: UUID, caption: String?, operation: SyncClientOperation) async throws -> Story?
    /// Deletes one of this person's stories for both partners.
    func delete(id: UUID, operation: SyncClientOperation) async throws
    /// Tells the server the partner's story was opened. The server keeps the first time.
    func markSeen(id: UUID) async throws
    /// Sets this person's note, or removes it when `text` is nil. Returns the note as stored.
    func submitNote(
        _ text: String?, owner: UUID, couple: UUID, operation: SyncClientOperation
    ) async throws -> StoryNote?
}

nonisolated struct LiveStoriesGateway: StoriesGateway {
    let client: PaeoniaConvexClient

    static func live() throws -> LiveStoriesGateway {
        LiveStoriesGateway(client: try PaeoniaConvexClientProvider.shared.client())
    }

    func post(id: UUID, mediaAssetID: UUID, caption: String?, operation: SyncClientOperation) async throws -> Story? {
        try await client.mutation(
            "stories:post_story",
            args: PostStoryRequest(
                id: id, mediaAssetID: mediaAssetID, caption: caption, operation: ClientOperationFields(operation)
            )
        )
    }

    func delete(id: UUID, operation: SyncClientOperation) async throws {
        try await client.mutation(
            "stories:delete_story",
            args: DeleteStoryRequest(id: id, operation: ClientOperationFields(operation))
        )
    }

    func markSeen(id: UUID) async throws {
        try await client.mutation("stories:mark_story_seen", args: ["p_story_id": id.uuidString])
    }

    private struct Notes: Decodable {
        let notes: [StoryNote]
    }

    func submitNote(
        _ text: String?, owner: UUID, couple: UUID, operation: SyncClientOperation
    ) async throws -> StoryNote? {
        await client.encryption.waitUntilConfirmed()
        let current = try client.encryption.requireOnlineIdentity()
        guard current.userID == owner, current.coupleID == couple, current.epochID != nil else {
            throw ContentProtectionError.revoked
        }
        return try await PaeoniaEncryption.$pendingIdentity.withValue(current) {
            do {
                return try await setNote(text, operation: operation)
            } catch let rotation as RotationRequired {
                if try await client.wasCommitted(operation, kind: "set_note", previousEpoch: rotation.previousEpoch) {
                    // A later note may already have superseded this one.
                    let page: Notes = try await client.query("stories:get_stories")
                    return page.notes.first { $0.userID == owner }
                }
                return try await PaeoniaEncryption.$retryEpoch.withValue(rotation.previousEpoch) {
                    try await setNote(text, operation: operation)
                }
            }
        }
    }

    func setNote(_ text: String?, operation: SyncClientOperation) async throws -> StoryNote? {
        try await client.mutation(
            "stories:set_note",
            args: SetNoteRequest(text: text, operation: ClientOperationFields(operation))
        )
    }
}

nonisolated private struct SetNoteRequest: Encodable {
    let text: String?
    let operation: ClientOperationFields

    enum CodingKeys: String, CodingKey {
        case text = "p_text"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        // `null` removes the note, so it is sent rather than left out.
        try container.encode(text, forKey: .text)
        try operation.encode(to: encoder)
    }
}

nonisolated private struct PostStoryRequest: Encodable {
    let id: UUID
    let mediaAssetID: UUID
    let caption: String?
    let operation: ClientOperationFields

    enum CodingKeys: String, CodingKey {
        case id = "p_story_id"
        case mediaAssetID = "p_media_asset_id"
        case caption = "p_caption"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(mediaAssetID, forKey: .mediaAssetID)
        try container.encodeIfPresent(caption, forKey: .caption)
        try operation.encode(to: encoder)
    }
}

nonisolated private struct DeleteStoryRequest: Encodable {
    let id: UUID
    let operation: ClientOperationFields

    enum CodingKeys: String, CodingKey {
        case id = "p_story_id"
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try operation.encode(to: encoder)
    }
}
