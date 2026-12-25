import Foundation

/// Keeps the partner's hearts current while the app is open. One subscription to
/// `hearts:get_hearts` carries how many hearts the partner has sent and how many
/// this person was shown. Each result goes into the cache, then Home re-reads.
nonisolated struct HeartsLiveFeed: LiveFeed {
    /// Hearts play only while Home is on screen.
    var activation: LiveFeedActivation {
        .whileNeeded([.usTab])
    }

    private let cache: any HeartsCaching

    init(cache: any HeartsCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "hearts:get_hearts",
            as: RemoteHeartsState.self,
            posting: .hearts,
            session: session,
            live: live
        ) {
            await cache.save($0, ownerUserID: session.userID)
        }
    }
}
