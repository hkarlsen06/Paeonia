@preconcurrency import ConvexMobile
import Foundation

/// Keeps the couple's reactions current while a screen that shows them is open.
/// `reactions:get_reactions` sends what changed after a cursor, a page at a time. The feed walks
/// the pages from a little before the stored cursor (`LiveFeedOverlap`) and applies each to the
/// cache, then `ReactionStore` re-reads. A page that read nothing has no cursor, and the feed
/// waits on it for the next change.
nonisolated struct ReactionsLiveFeed: LiveFeed {
    /// Stories and drawings show on Home, which also opens the game the partner is in, memories
    /// on the Memories tab, and game creations on the Games tab.
    var activation: LiveFeedActivation {
        .whileNeeded([.usTab, .memoriesTab, .gamesTab])
    }

    private let cache: any ReactionsCaching

    init(cache: any ReactionsCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        guard let coupleID = session.activeCoupleID else {
            return
        }

        await Self.pager.follow(
            from: await cache.cursor(ownerUserID: session.userID, coupleID: coupleID),
            encryption: live.encryption,
            subscribe: { cursor in
                var args: [String: ConvexEncodable?] = [:]
                if let cursor {
                    args["p_after"] = cursor
                }
                return live.subscribe("reactions:get_reactions", args: args, as: RemoteReactions.self)
            },
            apply: { page in
                guard page.nextCursor != nil else { return .saved(last: nil) }
                await cache.apply(page, ownerUserID: session.userID)
                // The write may have finished after a cancel. The coordinator waits for
                // this task before a privacy purge, so nothing is written after it.
                guard !Task.isCancelled else { return .stop }
                LocalStoreChanges.post(.reactions, ownerUserID: session.userID)
                return .saved(last: page.nextCursor)
            }
        )
    }

    private static let pager = LiveFeedOverlap.Pager<String>(
        position: { ReactionFeedCursor.position($0) },
        rereadingWindow: { ReactionFeedCursor.rereadingWindow($0) }
    )
}
