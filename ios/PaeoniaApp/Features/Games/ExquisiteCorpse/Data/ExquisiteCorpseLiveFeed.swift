import Foundation

/// Keeps the Exquisite corpse cache current while the app is open. One
/// subscription to `exquisiteCorpse:get_exquisite_corpse` carries the game, the
/// figure in progress, the latest finished figures, and the idea deck for this
/// person's next part. Each result goes into the cache, then the game re-reads.
nonisolated struct ExquisiteCorpseLiveFeed: LiveFeed {
    /// Read by the Games tab, and while the partner plays this game by the Home card
    /// and the tab badge.
    var activation: LiveFeedActivation {
        .gameState(.exquisiteCorpse)
    }

    private let cache: any ExquisiteCorpseCaching

    init(cache: any ExquisiteCorpseCaching = FileExquisiteCorpseCache.shared) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "exquisiteCorpse:get_exquisite_corpse",
            as: RemoteExquisiteCorpseState.self,
            posting: .games,
            session: session,
            live: live
        ) {
            await cache.saveState($0, ownerUserID: session.userID)
        }
    }
}
