import Foundation

/// Keeps this person's favorites current while the app is open, so a star is filled the
/// same on both of their devices and a favorite whose item was deleted drops out. Each
/// result of `favorites:list_favorites` goes into the cache, then the stars re-read.
nonisolated struct FavoritesLiveFeed: LiveFeed {
    /// Favorites show on every tab and in Search, which opens from any of them.
    var activation: LiveFeedActivation {
        .always
    }

    private let cache: any FavoritesCaching

    init(cache: any FavoritesCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "favorites:list_favorites",
            as: [FavoriteRef].self,
            posting: .favorites,
            session: session,
            live: live
        ) {
            await cache.save($0, ownerUserID: session.userID)
        }
    }
}
