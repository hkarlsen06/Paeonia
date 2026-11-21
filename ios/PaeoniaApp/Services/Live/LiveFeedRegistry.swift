import Foundation

/// The single list of live feeds. A feature adds one line to `makeFeeds`. Each
/// feed's `activation` says whether it runs always or only while a screen needs it.
///
/// ```swift
/// static func makeFeeds(stores: PaeoniaSyncServiceDefaults.Stores) -> [any LiveFeed] {
///     [
///         LocationLiveFeed(visibilityStore: stores.locationVisibilityStore),
///     ]
/// }
/// ```
nonisolated enum LiveFeedRegistry {
    static func makeFeeds(stores: PaeoniaSyncServiceDefaults.Stores) -> [any LiveFeed] {
        [
            AccessLiveFeed(snapshotStore: stores.accessSnapshotStore),
            RelationshipEventsLiveFeed.make(stores: stores),
            LocationVisibilityLiveFeed(
                visibilityStore: stores.locationVisibilityStore,
                pendingOperationStore: stores.pendingOperationStore
            ),
            WidgetCanvasLiveFeed(syncer: WidgetCanvasSyncServiceFactory.makeDefault(),
                                 descriptions: WidgetCanvasService.shared),
            MemoryLiveFeed(memoryStore: stores.memoryStore, stateStore: stores.stateStore),
            DailyChallengeLiveFeed(cache: FileDailyChallengeSnapshotCache.live()),
            ThreadChatLiveFeed(cache: FileThreadChatCache.shared),
            GamesOverviewLiveFeed(cache: FileGamesCache.shared),
            DrawAndGuessLiveFeed(cache: FileGamesCache.shared),
            StoryChainLiveFeed(cache: FileStoryChainCache.shared),
            MindMeldLiveFeed(cache: FileMindMeldCache.shared),
            PiccanteLiveFeed(cache: PiccanteCache.shared),
            ConsensioLiveFeed(cache: FileConsensioCache.shared),
            GuessMySpotLiveFeed(cache: FileGuessMySpotCache.shared),
            ExquisiteCorpseLiveFeed(cache: FileExquisiteCorpseCache.shared),
            BoardGamesLiveFeed(cache: FileBoardGamesCache.shared),
            BoardGameMarksLiveFeed(cache: FileBoardGamesCache.shared),
            HeartsLiveFeed(cache: FileHeartsCache.shared),
            CoupleDatesLiveFeed(cache: FileCoupleDatesCache.shared),
            VisitsLiveFeed(cache: FileVisitsCache.shared),
            StoriesLiveFeed(cache: FileStoriesCache.shared),
            MailLiveFeed(cache: FileMailCache.shared),
            ReactionsLiveFeed(cache: FileReactionsCache.shared),
            TopicsLiveFeed(cache: FileTopicsCache.shared),
            FavoritesLiveFeed(cache: FileFavoritesCache.shared),
            WidgetPhotoLiveFeed(cache: FileWidgetPhotoCache.shared),
            AppBadgeLiveFeed(),
            DeliveredNotificationsLiveFeed(),
        ]
    }
}
