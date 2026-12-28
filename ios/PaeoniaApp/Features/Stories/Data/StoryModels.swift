import Foundation

/// A photo or a short video, with an optional caption, that one partner shares as a small
/// check-in (`backend/convex/stories.ts`). It shows on Home for `lifetime` after it was posted,
/// then stays in the Stories section of Memories until its author deletes it.
nonisolated struct Story: Codable, Equatable, Identifiable, Sendable {
    let id: UUID
    let authorUserID: UUID
    let mediaAssetID: UUID
    let caption: String?
    var accessibilityText: String?
    let createdAt: Date
    /// When the partner first opened it. Nil until then.
    var seenAt: Date?
    /// Nil when the server no longer has the file, which then shows like a photo that failed.
    var mediaType: StoryMediaType?
    var width: Int?
    var height: Int?
    /// Set for a video.
    var durationMs: Int?
    /// True when it did not verify on this phone (`StoryProtection`). It then holds no caption or
    /// media details and shows like a photo that failed. Nil for any other story.
    var unreadable: Bool?
    /// This person shared it on this phone and the server does not have it yet. Never stored:
    /// such a story is built from its queued post (`PostStoryOperationPayload`).
    var isSending = false

    /// How long a story shows on Home.
    static let lifetime: TimeInterval = 24 * 60 * 60
    /// The composer caps captions at this many characters.
    static let maxCaptionLength = 100
    /// `post_story` counts code points, so a caption of emojis made of several can pass
    /// `maxCaptionLength` and still be refused.
    static let maxCaptionCodePoints = 200

    static func cappedCaption(_ caption: String) -> String {
        MemoryDataService.prefix(String(caption.prefix(maxCaptionLength)), fittingCodePoints: maxCaptionCodePoints)
    }
    /// The longest video a story takes. `post_story` refuses a longer one.
    static let maxVideoDurationMs = VideoLengthCap.oneMinute.maxDurationMs

    var isVideo: Bool {
        unreadable != true && mediaType == .video
    }

    var mediaContext: MediaReadContext {
        MediaReadContext(.story, parentID: id, authorID: authorUserID)
    }

    /// Placeholder IDs let sync replace the row or evict its old file. They must never
    /// turn into a render, prefetch or share request, even when the same ID is cached.
    var media: MediaReference? {
        guard unreadable != true, let mediaType else { return nil }
        return mediaType == .video ? .video(mediaAssetID, durationMs: durationMs) : .photo(mediaAssetID)
    }

    var displayMedia: DisplayMedia? {
        guard let media else { return nil }
        return DisplayMedia(reference: media, context: mediaContext)
    }

    struct DisplayMedia: Hashable, Sendable {
        let reference: MediaReference
        let context: MediaReadContext
        let cacheID: UUID?

        fileprivate init(reference: MediaReference, context: MediaReadContext) {
            self.reference = reference
            self.context = context
            let use = reference.isVideo ? context.video : context
            cacheID = use.cacheKey(for: reference.assetID)?.id
        }

        var isCurrent: Bool {
            let use = reference.isVideo ? context.video : context
            return cacheID != nil && cacheID == use.cacheKey(for: reference.assetID)?.id
        }
    }

    var expiresAt: Date {
        createdAt.addingTimeInterval(Self.lifetime)
    }

    func isOnHome(at now: Date) -> Bool {
        now < expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case authorUserID = "author_user_id"
        case mediaAssetID = "media_asset_id"
        case caption
        case accessibilityText = "accessibility_text"
        case createdAt = "created_at"
        case seenAt = "seen_at"
        case mediaType = "media_type"
        case width
        case height
        case durationMs = "duration_ms"
        case unreadable
    }
}

nonisolated enum StoryMediaType: String, Codable, Sendable {
    case image
    case video
}

/// A partner's short note, shown in a bubble over their avatar on Home for a day after
/// it was set. Each partner has at most one, and a new note replaces it.
nonisolated struct StoryNote: Codable, Equatable, Sendable {
    let userID: UUID
    let text: String
    let createdAt: Date
    /// True when it did not verify on this phone (`StoryProtection`). Its text is then empty
    /// and Home shows no bubble for it. Nil for any other note.
    var unreadable: Bool?

    /// The note editor caps notes at this many characters.
    static let maxLength = 60
    /// `set_note` counts code points, so a note of emojis made of several can pass
    /// `maxLength` and still be refused.
    static let maxCodePoints = 120

    static func capped(_ text: String) -> String {
        MemoryDataService.prefix(String(text.prefix(maxLength)), fittingCodePoints: maxCodePoints)
    }

    func isOnHome(at now: Date) -> Bool {
        now < createdAt.addingTimeInterval(Story.lifetime)
    }

    enum CodingKeys: String, CodingKey {
        case userID = "user_id"
        case text
        case createdAt = "created_at"
        case unreadable
    }
}

/// The couple's stories, newest first, and both partners' notes, as this phone knows them.
nonisolated struct StoriesSnapshot: Codable, Equatable, Sendable {
    var stories: [Story] = []
    var notes: [StoryNote] = []
    /// The last story the live feed got. Nil before the first page.
    var cursor: StoriesFeedCursor?
    /// The last post the server refused for good, kept with its media so the person can try
    /// again from the composer. Its video file stays until then (`OutgoingMediaSweep`).
    var refusedPost: PostStoryOperationPayload?
    var unconfirmedPostID: UUID?
    /// Stories the person deleted while their post was still queued, after a try that may have
    /// reached the server. Their queued post deletes them instead, and nothing shows them.
    var takenBackPostIDs: Set<UUID> = []

    /// Only what this person posted and the partner never got, and which posts they took back.
    var ownPosts: Self {
        Self(refusedPost: refusedPost, unconfirmedPostID: unconfirmedPostID, takenBackPostIDs: takenBackPostIDs)
    }

    /// `userID`'s note while it is still on Home. An unreadable note shows nothing.
    func note(of userID: UUID?, at now: Date) -> StoryNote? {
        notes.first { $0.userID == userID && $0.isOnHome(at: now) && $0.unreadable != true }
    }

    /// Applies one page of `stories:get_stories`: each story replaces the one with its id, a
    /// deleted one goes, the notes are the page's, and the cursor moves forward to the page's last
    /// story. The live feed reads a little before the cursor again, so a page can end before it.
    /// A page of another couple than the cursor's starts over.
    mutating func apply(_ page: RemoteStories) {
        if let cursor, cursor.coupleID != page.coupleID {
            stories = []
            self.cursor = nil
        }
        for change in page.stories {
            stories.removeAll { $0.id == change.story.id }
            if !change.isDeleted {
                stories.append(change.story)
            }
        }
        stories.sort { $0.createdAt > $1.createdAt }
        notes = page.notes
        if let last = page.stories.last {
            let next = StoriesFeedCursor(coupleID: page.coupleID, updatedAt: last.updatedAt, storyID: last.story.id)
            if let kept = cursor?.position, let reached = next.position, reached <= kept {
                return
            }
            cursor = next
        }
    }
}

/// Where `stories:get_stories` goes on from: the change time and id of the last story the phone got.
nonisolated struct StoriesFeedCursor: Codable, Equatable, Sendable {
    let coupleID: UUID
    /// The server's own timestamp text, so the next request names exactly the same instant.
    let updatedAt: String
    let storyID: UUID

    /// Where the story sits in the feed's order, or nil when the timestamp does not read as one.
    var position: LiveFeedPosition? {
        LiveFeedOverlap.date(fromServerTimestamp: updatedAt).map { LiveFeedPosition(updatedAt: $0, id: storyID) }
    }

    /// A cursor `LiveFeedOverlap.window` earlier, so a read from it gets the stories that changed
    /// just before this one again. Itself when its timestamp does not read as one.
    var rereadingWindow: StoriesFeedCursor {
        guard let date = LiveFeedOverlap.date(fromServerTimestamp: updatedAt) else { return self }
        return StoriesFeedCursor(
            coupleID: coupleID,
            updatedAt: LiveFeedOverlap.timestamp(date.addingTimeInterval(-LiveFeedOverlap.window)),
            storyID: LiveFeedOverlap.lowestID
        )
    }
}

/// A story as `stories:get_stories` sends it: the story and when it last changed.
nonisolated struct StoryChange: Decodable, Equatable, Sendable {
    let story: Story
    let updatedAt: String
    let isDeleted: Bool

    private enum CodingKeys: String, CodingKey {
        case updatedAt = "updated_at"
        case deletedAt = "deleted_at"
    }

    init(story: Story, updatedAt: String, isDeleted: Bool = false) {
        self.story = story
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }

    init(from decoder: any Decoder) throws {
        story = try Story(from: decoder)
        let container = try decoder.container(keyedBy: CodingKeys.self)
        updatedAt = try container.decode(String.self, forKey: .updatedAt)
        isDeleted = try container.decodeIfPresent(String.self, forKey: .deletedAt) != nil
    }
}

/// One page of `stories:get_stories`: the stories that changed after the phone's cursor, oldest
/// change first, and both notes.
nonisolated struct RemoteStories: Decodable, Equatable, Sendable {
    let coupleID: UUID
    let stories: [StoryChange]
    let notes: [StoryNote]

    enum CodingKeys: String, CodingKey {
        case coupleID = "couple_id"
        case stories
        case notes
    }
}

/// One person's stories as Home shows them.
nonisolated enum StoryRingState: Equatable, Sendable {
    /// Nothing posted in the last day.
    case noStory
    /// Stories the viewer has not opened yet.
    case unseen
    /// Every story was opened already.
    case seen
}

/// Pure rules for which stories show where, so the views and tests share them.
nonisolated enum StoryTimeline {
    /// `author`'s stories still on Home, oldest first, which is the order they play in.
    static func onHome(_ stories: [Story], author: UUID?, at now: Date) -> [Story] {
        stories
            .filter { $0.authorUserID == author && $0.isOnHome(at: now) }
            .sorted { $0.createdAt < $1.createdAt }
    }

    /// The partner's ring. A story counts as seen once `seenAt` is set, by the server
    /// or by this phone right after it opened it.
    static func partnerRing(_ stories: [Story], partner: UUID?, at now: Date) -> StoryRingState {
        let shown = onHome(stories, author: partner, at: now)
        if shown.isEmpty { return .noStory }
        return shown.contains { $0.seenAt == nil } ? .unseen : .seen
    }

    /// How many of the partner's stories on Home this person has not opened, for the
    /// Us tab badge. Matches `home` in `badges:get_badges`.
    static func unseenCount(_ stories: [Story], partner: UUID?, at now: Date) -> Int {
        onHome(stories, author: partner, at: now).count(where: { $0.seenAt == nil })
    }

    /// When the next unseen partner story leaves Home, so the badge can drop it then.
    static func nextUnseenExpiry(_ stories: [Story], partner: UUID?, at now: Date) -> Date? {
        onHome(stories, author: partner, at: now)
            .filter { $0.seenAt == nil }
            .map(\.expiresAt)
            .min()
    }

    /// Where the partner's stories start playing: the oldest one not opened yet,
    /// or the first one when all were opened.
    static func startIndex(in stories: [Story]) -> Int {
        stories.firstIndex { $0.seenAt == nil } ?? 0
    }

    /// The cached stories and `author`'s queued posts the cache does not hold yet, newest first.
    /// A post the person took back shows nowhere.
    static func shown(_ cached: StoriesSnapshot, queued: [PostStoryOperationPayload], author: UUID) -> [Story] {
        let kept = cached.stories.filter { !cached.takenBackPostIDs.contains($0.id) }
        let known = Set(kept.map(\.id)).union(cached.takenBackPostIDs)
        let sending = queued.filter { !known.contains($0.storyID) }.map { $0.sendingStory(by: author) }
        return (sending + kept).sorted { $0.createdAt > $1.createdAt }
    }
}

/// A push asked to open one story. Each request is its own value, so asking for the same story twice
/// opens it twice.
struct StoryOpenRequest: Equatable {
    let id = UUID()
    let storyID: UUID
    let showsReplies: Bool
}

nonisolated enum StoriesError: Equatable, Sendable {
    case postFailed
    case photoUnreadable
    case videoUnreadable
    case deleteOffline
    case deleteFailed
    case noteOffline
    case noteFailed

    var message: String {
        switch self {
        case .postFailed:
            String(localized: .storiesErrorPostFailed)
        case .photoUnreadable:
            String(localized: .storiesErrorPhotoUnreadable)
        case .videoUnreadable:
            String(localized: .mediaVideoPrepareFailed)
        case .deleteOffline:
            String(localized: .storiesErrorDeleteOffline)
        case .deleteFailed:
            String(localized: .storiesErrorDeleteFailed)
        case .noteOffline:
            String(localized: .storiesErrorNoteOffline)
        case .noteFailed:
            String(localized: .storiesErrorNoteFailed)
        }
    }
}
