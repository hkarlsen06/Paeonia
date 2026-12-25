import Foundation

/// Keeps the Mind Meld cache current while the app is open. One subscription to
/// `mindMeld:get_mind_meld` carries the game with its rounds and the couple's
/// numbers. Each result goes into the cache, then the game re-reads.
nonisolated struct MindMeldLiveFeed: LiveFeed {
    /// Read by the Games tab, and while the partner plays this game by the Home card
    /// and the tab badge.
    var activation: LiveFeedActivation {
        .gameState(.mindMeld)
    }

    private let cache: any MindMeldCaching

    init(cache: any MindMeldCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "mindMeld:get_mind_meld",
            as: RemoteMindMeldState.self,
            posting: .games,
            session: session,
            live: live
        ) {
            await cache.saveState($0, ownerUserID: session.userID)
        }
    }
}
