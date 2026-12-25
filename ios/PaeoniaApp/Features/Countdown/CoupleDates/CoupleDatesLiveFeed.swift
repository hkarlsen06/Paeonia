import Foundation

/// Keeps the couple's countdowns and birthdays current while the app is open. Each
/// result of `countdowns:get_countdowns` goes into the cache, then the timeline re-reads.
nonisolated struct CoupleDatesLiveFeed: LiveFeed {
    /// Home shows the dates and the You tab edits them.
    var activation: LiveFeedActivation {
        .whileNeeded([.usTab, .settingsTab])
    }

    private let cache: any CoupleDatesCaching

    init(cache: any CoupleDatesCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "countdowns:get_countdowns",
            as: RemoteCoupleDates.self,
            posting: .coupleDates,
            session: session,
            live: live
        ) {
            await cache.save($0.dates, ownerUserID: session.userID)
        }
    }
}
