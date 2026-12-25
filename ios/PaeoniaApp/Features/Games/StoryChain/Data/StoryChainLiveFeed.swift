import Foundation

/// Keeps the Story Chain cache current while the app is open. One subscription
/// to `storyChain:get_story_chain` carries the game, the current and previous
/// story, and the opening and word suggestions. Each result goes into the
/// cache, then the game re-reads. The couple's settings and the partner's
/// presence come from `GamesOverviewLiveFeed`.
nonisolated struct StoryChainLiveFeed: LiveFeed {
    /// Read by the Games tab, and while the partner plays this game by the Home card
    /// and the tab badge.
    var activation: LiveFeedActivation {
        .gameState(.storyChain)
    }

    private let cache: any StoryChainCaching

    init(cache: any StoryChainCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "storyChain:get_story_chain",
            as: RemoteStoryChainState.self,
            posting: .games,
            session: session,
            live: live
        ) {
            await cache.saveState($0, ownerUserID: session.userID)
        }
    }
}
