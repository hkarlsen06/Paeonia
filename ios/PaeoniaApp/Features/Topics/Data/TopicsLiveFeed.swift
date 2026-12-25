import Foundation

/// Keeps the topics overview current while the app is open, so the Topics card on
/// the Questions tab shows what the partner answered without a reload. Each result
/// goes into the cache, then the Topics view model re-reads.
nonisolated struct TopicsLiveFeed: LiveFeed {
    /// Only the Topics card and shelf on the Questions tab read the overview.
    var activation: LiveFeedActivation {
        .whileNeeded([.questionsTab])
    }

    private let cache: any TopicsCaching

    init(cache: any TopicsCaching) {
        self.cache = cache
    }

    func run(session: SyncSession, live: LiveQueryService) async {
        await follow(
            "topics:get_topics_overview",
            as: RemoteTopicsOverview.self,
            posting: .topics,
            session: session,
            live: live
        ) {
            await cache.saveOverview($0, ownerUserID: session.userID)
        }
    }
}
