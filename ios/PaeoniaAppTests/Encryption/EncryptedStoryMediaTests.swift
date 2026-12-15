import Foundation
import Testing
@testable import PaeoniaApp

struct EncryptedStoryMediaTests {
    private struct Feed: Decodable {
        let stories: [Story]
    }

    @Test func aStoryCanOnlyDisplayItsOwnAuthenticatedMedia() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let owner = try alice.requireIdentity()
        let item = MediaFileIdentity(
            id: UUID(), ownerUserID: owner.userID, parentID: UUID(), reserveOperationID: UUID(),
            purpose: "story_photo", mediaType: "image"
        )
        let sealed = try EncryptedMedia.seal(
            EncryptedMediaTests.photo(), metadata: EncryptedMediaTests.jpeg, item: item, audience: .shared,
            encryption: alice
        )
        let fields = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(sealed.reference)) as? [String: Any]
        )
        let time = "2026-12-14T00:00:00.000Z"
        let original: [String: Any] = [
            "id": item.parentID.encryptionID, "author_user_id": owner.userID.encryptionID,
            "media_asset_id": item.id.encryptionID, "media_type": "image", "encrypted_media": fields,
            "width": 999, "height": 998, "caption": NSNull(), "created_at": time, "updated_at": time
        ]
        let altered = substitutions(fields: fields, partner: try bob.requireIdentity().userID)
        let rows = [original] + altered.map { original.merging($0) { _, value in value } }
        let wire = try JSONSerialization.data(withJSONObject: [
            "couple_id": try #require(owner.coupleID).encryptionID, "notes": [], "stories": rows
        ])
        let data = try ContentWire.live(wire, path: "stories:get_stories", encryption: bob)
        let stories = try PaeoniaConvexClient.decoder.decode(Feed.self, from: data).stories
        #expect(stories.count == rows.count)
        let readable = try #require(stories.first)
        #expect(readable.width == EncryptedMediaTests.jpeg.width)
        #expect(readable.height == EncryptedMediaTests.jpeg.height)
        #expect(readable.displayMedia?.reference == .photo(item.id))
        #expect(readable.displayMedia?.context == .init(.story, parentID: item.parentID, authorID: owner.userID))
        for story in stories.dropFirst() {
            #expect(story.unreadable == true)
            #expect(story.displayMedia == nil)
            #expect(story.media == nil)
        }
    }

    private func substitutions(fields: [String: Any], partner: UUID) -> [[String: Any]] {
        [
            ["media_asset_id": UUID().encryptionID], ["id": UUID().encryptionID],
            ["author_user_id": partner.encryptionID], ["media_type": "video"], ["encrypted_media": NSNull()]
        ] + [
            ["reserved_by_client_operation_id": UUID().encryptionID],
            ["upload_purpose": "memory_photo"], ["sha256": String(repeating: "1", count: 64)]
        ].map { change in ["encrypted_media": fields.merging(change) { _, value in value }] }
    }

    @Test func unreadableOverridesAnEarlierPhotoOrVideoOfTheSameID() {
        let author = UUID()
        var story = Story(id: UUID(), authorUserID: author, mediaAssetID: UUID(), caption: nil, createdAt: .now)
        for type in [StoryMediaType.image, .video] {
            story.mediaType = type
            story.unreadable = nil
            #expect(story.displayMedia != nil)
            story.unreadable = true
            #expect(story.displayMedia == nil)
            #expect(story.media == nil)
            #expect(!story.isVideo)
        }
    }
}
