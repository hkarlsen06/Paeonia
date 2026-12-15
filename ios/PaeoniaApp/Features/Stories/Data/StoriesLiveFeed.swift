@preconcurrency import ConvexMobile
import Foundation

/// Keeps the couple's stories and notes current while the app is open.
/// `stories:get_stories` sends the stories that changed after a cursor, a page at a time, and
/// both notes. The feed walks the pages from a little before the stored cursor (`LiveFeedOverlap`)
/// and applies each result to the cache, then Home and the archive re-read. A result with stories
/// moves the feed on to its last story. A result without, such as a new note, is applied and the
/// feed keeps listening.
nonisolated struct StoriesLiveFeed: LiveFeed {
    /// The Us tab badge counts unseen stories on every tab.
    var activation: LiveFeedActivation {
        .always
    }

    private let cache: any StoriesCaching

    init(cache: any StoriesCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        guard let coupleID = session.activeCoupleID else {
            return
        }

        // Read once, before anything else: a page that arrives after a sign-out or privacy purge
        // must find the newer generation and write nothing, so it can't bring the stories back.
        let generation = await cache.purgeGeneration
        let kept = await cache.snapshot(ownerUserID: session.userID).cursor
        await Self.pager.follow(
            from: kept?.coupleID == coupleID ? kept : nil,
            encryption: live.encryption,
            subscribe: { cursor in
                live.subscribe("stories:get_stories", args: Self.arguments(for: cursor), as: RemoteStories.self)
            },
            apply: { page in
                guard !Task.isCancelled, page.coupleID == coupleID,
                      await cache.update(ownerUserID: session.userID, ifGeneration: generation, { $0.apply(page) }),
                      !Task.isCancelled
                else {
                    return .stop
                }
                LocalStoreChanges.post(.stories, ownerUserID: session.userID)
                return .saved(last: page.stories.last.map {
                    StoriesFeedCursor(coupleID: page.coupleID, updatedAt: $0.updatedAt, storyID: $0.story.id)
                })
            }
        )
    }

    private static let pager = LiveFeedOverlap.Pager<StoriesFeedCursor>(
        position: { $0.position },
        rereadingWindow: { $0.rereadingWindow }
    )

    private static func arguments(for cursor: StoriesFeedCursor?) -> [String: ConvexEncodable?] {
        guard let cursor else {
            return [:]
        }
        return ["p_updated_after": cursor.updatedAt, "p_cursor_story_id": cursor.storyID.uuidString.lowercased()]
    }
}
