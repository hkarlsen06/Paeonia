import Foundation

/// Keeps the Guess my spot cache current while the app is open. One subscription
/// to `guessMySpot:get_guess_my_spot` carries the game and its two newest rounds.
/// Each result goes into the cache, then the game re-reads.
nonisolated struct GuessMySpotLiveFeed: LiveFeed {
    /// Read by the Games tab, and while the partner plays this game by the Home card
    /// and the tab badge.
    /// The Memories tab draws the rounds on its map.
    var activation: LiveFeedActivation {
        .gameState(.guessMySpot, also: [.memoriesTab])
    }

    private let cache: any GuessMySpotCaching

    init(cache: any GuessMySpotCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "guessMySpot:get_guess_my_spot",
            as: RemoteGuessMySpotState.self,
            posting: .games,
            session: session,
            live: live
        ) {
            await cache.saveState($0, ownerUserID: session.userID)
        }
    }
}
