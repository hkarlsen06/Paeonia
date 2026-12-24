import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct StoryProtectionTests {
    private typealias Row = [String: Any]
    private static let feed = "stories:get_stories"
    private static let time = "2026-12-14T00:00:00.000Z"

    /// A live story as the server sends it, sealed by `author` the way the app posts one.
    private static func story(by author: PaeoniaEncryption, caption: String? = "hello") throws -> Row {
        let identity = try author.requireIdentity()
        let storyID = UUID()
        let item = MediaFileIdentity(
            id: UUID(), ownerUserID: identity.userID, parentID: storyID, reserveOperationID: UUID(),
            purpose: "story_photo", mediaType: "image"
        )
        let upload = try EncryptedMedia.seal(
            EncryptedMediaTests.photo(), metadata: EncryptedMediaTests.jpeg, item: item, audience: .shared,
            encryption: author
        )
        var row: Row = [
            "id": storyID.encryptionID, "author_user_id": identity.userID.encryptionID,
            "media_asset_id": item.id.encryptionID,
            "encrypted_media": try JSONSerialization.jsonObject(with: JSONEncoder().encode(upload.reference)),
            "caption": NSNull(), "media_type": "image", "mime_type": EncryptedMedia.mimeType,
            "width": NSNull(), "height": NSNull(), "duration_ms": NSNull(), "accessibility_text": NSNull(),
            "created_at": time, "updated_at": time, "seen_at": NSNull(), "deleted_at": NSNull()
        ]
        if let caption {
            let revision = UUID()
            row["caption"] = try author.sealText(caption, for: ContentBinding(
                "story_caption", object: storyID.encryptionID, revision: revision.encryptionID
            ))
            row["caption_revision"] = revision.encryptionID
        }
        return row
    }

    private static func note(by author: PaeoniaEncryption, _ text: String) throws -> Row {
        let user = try author.requireIdentity().userID.encryptionID
        let revision = UUID().encryptionID
        return [
            "user_id": user, "created_at": time, "text_revision": revision,
            "text": try author.sealText(text, for: ContentBinding("note", object: user, revision: revision))
        ]
    }

    private static func page(_ reader: PaeoniaEncryption, stories: [Row], notes: [Row] = []) throws -> Data {
        let couple = try #require(try reader.requireIdentity().coupleID)
        return try JSONSerialization.data(withJSONObject: [
            "couple_id": couple.encryptionID, "stories": stories, "notes": notes
        ])
    }

    private static func open(_ data: Data, _ reader: PaeoniaEncryption) throws -> (page: RemoteStories, json: String) {
        let open = try ContentWire.live(data, path: feed, encryption: reader)
        let page = try PaeoniaConvexClient.decoder.decode(RemoteStories.self, from: open)
        return (page, try #require(String(bytes: open, encoding: .utf8)))
    }

    /// The same sealed value with a broken signature.
    private static func tampered(_ sealed: Any?) throws -> String {
        let value = try #require(sealed as? String)
        return String(value.dropLast(6)) + "AAAA=="
    }

    /// The same sealed value claiming a signer this phone never verified.
    private static func unknownSigner(_ sealed: Any?) throws -> String {
        var fields = try #require(sealed as? String).split(separator: ".", omittingEmptySubsequences: false)
        fields[5] = Substring(UUID().encryptionID)
        return fields.joined(separator: ".")
    }

    @Test func aMissingHistoryGrantHidesOnlyTheVerifiedDescriptionUntilApproval() throws {
        let pair = EncryptionFixture.Pair()
        let alice = PaeoniaEncryption.inMemory()
        alice.install(pair.session(for: pair.alice))
        let bob = PaeoniaEncryption.inMemory()
        let original = pair.session(for: pair.bob)
        var limited = EncryptionSession(
            identity: original.identity, archiveID: original.archiveID, archiveKey: original.archiveKey,
            signingKey: original.signingKey, archives: original.archives, epochs: [:], signers: original.signers
        )
        limited.released[pair.epoch] = try original.sharedKey(for: pair.epoch)
        bob.install(limited)
        var row = try Self.story(by: alice)
        let rawID = try #require(row["id"] as? String)
        let id = try #require(UUID(uuidString: rawID))
        let description = try MediaDescriptionProtection.seal(
            "A poppy", object: id, revision: UUID(), encryption: alice
        )
        row["accessibility_text"] = description
        let bytes = try Self.page(bob, stories: [row])
        let filtered = try Self.open(bytes, bob)
        let story = try #require(filtered.page.stories.first?.story)
        #expect(story.caption == "hello")
        #expect(story.accessibilityText == nil)
        #expect(story.mediaType == .image)
        #expect(!filtered.json.contains(description))
        var altered = row
        altered["accessibility_text"] = try Self.tampered(description)
        let refused = try Self.open(Self.page(bob, stories: [altered]), bob)
        #expect(refused.page.stories.first?.story.unreadable == true)
        let header = try ContentCipher(description).header
        limited.releasedItems[header.encoded.transcriptHash] = try original.wrappingKey(for: header)
        bob.install(limited)
        #expect(try Self.open(bytes, bob).page.stories.first?.story.accessibilityText == "A poppy")
    }

    @Test func oneUnverifiedStoryBecomesAPlaceholderAndTheRestOfThePageShows() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let valid = try Self.story(by: alice)
        let other = try Self.story(by: alice, caption: "other")
        var swapped = try Self.story(by: alice)
        swapped["caption"] = other["caption"]
        var signature = try Self.story(by: alice)
        signature["caption"] = try Self.tampered(signature["caption"])
        var signer = try Self.story(by: alice)
        signer["caption"] = try Self.unknownSigner(signer["caption"])
        var withoutMedia = try Self.story(by: alice)
        withoutMedia["encrypted_media"] = nil
        var legacy = try Self.story(by: alice, caption: nil)
        legacy["caption"] = "legacy-canary"
        var stranger = try Self.story(by: alice)
        stranger["author_user_id"] = UUID().encryptionID
        let broken = [swapped, signature, signer, withoutMedia, legacy, stranger]
        let (page, json) = try Self.open(Self.page(bob, stories: [valid] + broken), bob)

        #expect(page.stories.count == 7)
        let shown = try #require(page.stories.first?.story)
        #expect(shown.caption == "hello")
        #expect(shown.unreadable == nil)
        #expect(shown.mediaType == .image)
        #expect(shown.width == 20)
        for (change, row) in zip(page.stories.dropFirst(), broken) {
            #expect(change.story.id.encryptionID == row["id"] as? String)
            #expect(change.story.unreadable == true)
            #expect(change.story.caption == nil)
            #expect(change.story.mediaType == nil)
            #expect(change.story.width == nil)
            #expect(change.story.accessibilityText == nil)
            if let caption = row["caption"] as? String { #expect(!json.contains(caption)) }
            let descriptor = (row["encrypted_media"] as? Row)?["encrypted_descriptor"] as? String
            if let descriptor { #expect(!json.contains(descriptor)) }
        }
        #expect(!json.contains("legacy-canary"))
    }

    @Test func oneUnverifiedNoteShowsNoBubbleAndTheOtherStillShows() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        var tampered = try Self.note(by: bob, "mine")
        tampered["text"] = try Self.tampered(tampered["text"])
        var legacy = try Self.note(by: alice, "unused")
        legacy["text"] = "legacy-note-canary"
        legacy["text_revision"] = nil
        let pages = try [[Self.note(by: alice, "coffee?"), tampered], [legacy, Self.note(by: bob, "tea?")]]
        let people = try [alice, bob].map { try $0.requireIdentity().userID }
        for notes in pages {
            let (page, json) = try Self.open(Self.page(bob, stories: [], notes: notes), bob)
            let snapshot = StoriesSnapshot(notes: page.notes)
            let now = try #require(page.notes.first?.createdAt)
            let shown = people.compactMap { snapshot.note(of: $0, at: now)?.text }
            #expect(shown.count == 1)
            #expect(page.notes.filter { $0.unreadable == true }.map(\.text.isEmpty) == [true])
            #expect(!json.contains(try #require(tampered["text"] as? String)))
            #expect(!json.contains("legacy-note-canary"))
        }
    }

    @Test func aPlaceholderReplacesTheCopyThePhoneAlreadyHad() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        var row = try Self.story(by: alice, caption: "earlier secret")
        var snapshot = StoriesSnapshot()
        let first = try Self.page(bob, stories: [row], notes: [Self.note(by: alice, "old-note-secret")])
        snapshot.apply(try Self.open(first, bob).page)
        #expect(snapshot.stories.first?.caption == "earlier secret")

        row["caption"] = try Self.tampered(row["caption"])
        var note = try Self.note(by: alice, "new")
        note["text"] = try Self.tampered(note["text"])
        snapshot.apply(try Self.open(Self.page(bob, stories: [row], notes: [note]), bob).page)
        #expect(snapshot.stories.count == 1)
        #expect(snapshot.stories.first?.caption == nil)
        #expect(snapshot.stories.first?.unreadable == true)
        #expect(snapshot.notes.map(\.text) == [""])
        let encoded = try #require(String(bytes: JSONEncoder().encode(snapshot), encoding: .utf8))
        #expect(!encoded.contains("earlier secret"))
        #expect(!encoded.contains("old-note-secret"))
    }

    @Test func twoNotesFromOnePersonShowNeither() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let data = try Self.page(bob, stories: [], notes: [Self.note(by: alice, "one"), Self.note(by: alice, "two")])
        let page = try Self.open(data, bob).page
        #expect(page.notes.map(\.unreadable) == [true, true])
        #expect(!page.notes.contains { ["one", "two"].contains($0.text) })
    }

    @Test func aLockedSessionAndAnotherCoupleStillFailTheWholePage() throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let data = try Self.page(bob, stories: [Self.story(by: alice)])
        var other = try #require(try JSONSerialization.jsonObject(with: data) as? Row)
        other["couple_id"] = UUID().encryptionID
        #expect(throws: ContentProtectionError.wrongContext) {
            try ContentWire.live(JSONSerialization.data(withJSONObject: other), path: Self.feed, encryption: bob)
        }
        bob.lock()
        #expect(throws: ContentProtectionError.locked) {
            try ContentWire.live(data, path: Self.feed, encryption: bob)
        }
    }

    @Test func aWriteAnswerThatDoesNotVerifyFails() throws {
        let (alice, _) = try EncryptionFixture.makePair()
        var story = try Self.story(by: alice)
        story["caption"] = try Self.tampered(story["caption"])
        var withoutMedia = try Self.story(by: alice)
        withoutMedia["encrypted_media"] = nil
        var note = try Self.note(by: alice, "hi")
        note["text"] = try Self.tampered(note["text"])
        let answers = [("stories:post_story", story), ("stories:post_story", withoutMedia), ("stories:set_note", note)]
        for (path, value) in answers {
            let body = try JSONSerialization.data(withJSONObject: ["status": "success", "value": value])
            #expect(throws: (any Error).self) {
                try ContentWire.response(body, path: path, encryption: alice)
            }
        }
    }

    @Test func aPageAfterAPurgeWritesNothingAndAnUnverifiedRowDoesNotStallTheFeed() async throws {
        let (alice, bob) = try EncryptionFixture.makePair()
        let identity = try bob.requireIdentity()
        let cache = InMemoryStoriesCache()
        let transport = StoryPageTransport()
        let session = SyncSession(userID: identity.userID, activeCoupleID: identity.coupleID)
        let live = LiveQueryService(transport: transport, encryption: bob)
        let task = Task { await StoriesLiveFeed(cache: cache).run(session: session, live: live) }
        defer { task.cancel() }

        try #require(await waitUntil { transport.count == 1 })
        var broken = try Self.story(by: alice)
        broken["caption"] = try Self.tampered(broken["caption"])
        transport.send(try Self.page(bob, stories: [broken, Self.story(by: alice)]))
        try #require(await waitUntil { await cache.snapshot(ownerUserID: identity.userID).stories.count == 2 })
        let stories = await cache.snapshot(ownerUserID: identity.userID).stories
        #expect(stories.filter { $0.unreadable != true }.map(\.caption) == ["hello"])

        // The feed moved on to the page's last story. Its answer arrives after a sign-out purge.
        try #require(await waitUntil { transport.count == 2 })
        await cache.clearAll()
        transport.send(try Self.page(bob, stories: [Self.story(by: alice, caption: "late")]))
        try await Task.sleep(for: .milliseconds(200))
        #expect(await cache.snapshot(ownerUserID: identity.userID) == StoriesSnapshot())
    }
}

/// Hands each `stories:get_stories` subscription the raw rows a test builds.
private final class StoryPageTransport: LiveQueryTransport, @unchecked Sendable {
    private let continuations = LockedBox<[AsyncThrowingStream<LiveTransportEvent, any Error>.Continuation]>([])

    var count: Int {
        continuations.value.count
    }

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        AsyncThrowingStream { continuation in
            self.continuations.mutate { $0.append(continuation) }
        }
    }

    /// Sends to the newest subscription, like the server pushes to the live one.
    func send(_ data: Data) {
        continuations.value.last?.yield(.value(data))
    }
}
