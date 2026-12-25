import Foundation

/// Keeps the Consensio cache current while the app is open. One subscription to
/// `consensio:get_consensio` carries the game and its two newest rounds. Each
/// result goes into the cache, then the game re-reads.
nonisolated struct ConsensioLiveFeed: LiveFeed {
    /// Read by the Games tab, and while the partner plays this game by the Home card
    /// and the tab badge.
    var activation: LiveFeedActivation {
        .gameState(.consensio)
    }

    private let cache: any ConsensioCaching

    init(cache: any ConsensioCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "consensio:get_consensio",
            as: RemoteConsensioState.self,
            posting: .games,
            session: session,
            live: live
        ) {
            await cache.saveState($0, ownerUserID: session.userID)
        }
    }
}
