import Foundation

/// Keeps the couple's visits and list current while the Us tab shows them. Each result of
/// `visits:get_visits` goes into the cache, then the card and the visit screen re-read.
nonisolated struct VisitsLiveFeed: LiveFeed {
    /// The Us tab card, the visit screen and the dates timeline all open from the Us tab.
    var activation: LiveFeedActivation {
        .whileNeeded([.usTab])
    }

    private let cache: any VisitsCaching

    init(cache: any VisitsCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "visits:get_visits",
            as: RemoteCoupleVisits.self,
            posting: .visits,
            session: session,
            live: live
        ) {
            await cache.save($0.state, ownerUserID: session.userID)
        }
    }
}
