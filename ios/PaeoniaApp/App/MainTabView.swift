import SwiftUI

/// Who is signed in and who they are paired with, as the tabs need it.
struct MainTabIdentity: Equatable {
    var currentUserID: UUID?
    var currentDisplayName: String?
    var currentProfilePhotoAssetID: UUID?
    var currentCustomProfilePhotoAssetID: UUID?
    var currentProviderProfilePhotoAssetID: UUID?
    var partnerUserID: UUID?
    /// What this person calls their partner. Show `partnerDisplayName`, never the partner's own name.
    var partnerName: PartnerName?
    var partnerProfilePhotoAssetID: UUID?
    /// The active couple, needed to create new memories. It also keys Home's "Things to
    /// try together" card, which belongs to one couple. Cosmetic for the rest of the
    /// tabs, so it must not be part of their load-bearing `.task(id:)` keys.
    var coupleID: UUID?
    /// The day the relationship started (`yyyy-MM-dd`), used by the Us tab milestone
    /// countdown. Display-only, so it never keys a load.
    var relationshipStartedOn: String?
    /// What this person has without their partner's subscription. The leave
    /// confirmation says what happens to it.
    var ownAccess: OwnAccess = .nothing
    /// The notice Home shows before access ends. Display-only.
    var accessNotice: AccessNotice?
    var avatarDecorations = CoupleAvatarDecorations()

    /// The partner's name as this person sees it: their nickname, otherwise the partner's own name.
    var partnerDisplayName: String? {
        partnerName?.display
    }
}

/// Keys the tab bar's loads that wait for the cold-launch intro. Like the plain
/// user key, it leaves out names and photos, so those arriving never restart a load.
private struct IntroGatedLoadKey: Hashable {
    var userID: UUID?
    var introComplete: Bool
}

/// Root-owned work the tabs ask for.
struct MainTabActions {
    var openWidgetDrawing: () -> Void = {}
    /// The map card's Share button. Turns sharing on and offers sharing while closed.
    var shareLocation: @MainActor () async -> Void = {}
    /// The person answered a question or sent a drawing.
    var sentSomethingToPartner: (PartnerShare) -> Void = { _ in }
    /// The first day's question closed with both partners' answers revealed. Its
    /// ending takes the place of `sentSomethingToPartner` for that answer.
    var answeredFirstQuestionTogether: () -> Void = {}
    /// Today's question, opened at the end of the first day sequence, closed, or the
    /// link found it answered already and opened nothing. The first day is over.
    var firstDayQuestionClosed: () -> Void = {}
    /// Pull-to-refresh on Home, after the daily challenge refresh.
    var refreshHome: () async -> Void = {}
    /// Runs one sync pass so a daily challenge refresh sees partner answers.
    var refreshDailyChallenge: () async -> Void = {}
    /// Sends local changes (answers, memories, start date) now.
    var syncAfterLocalChange: @MainActor @Sendable () async -> Void = {}
    /// The user unpaired, so the root resolves access again.
    var leftRelationship: () -> Void = {}
    var logOut: () -> Void = {}
    /// True while a log-out runs, so the log-out row shows progress.
    var isLoggingOut = false
    /// Runs after the paired Settings confirmation. Auth/session lifecycle
    /// stays rooted rather than being duplicated in the Settings view model.
    var deleteAccount: () -> Void = {}
    /// Saves the paired user's canonical profile through the root-owned auth
    /// service so every tab receives the resulting session in one update.
    var updateProfile: @MainActor @Sendable (String, AuthProfilePhotoUpdate) async -> Bool = { _, _ in false }
    /// Re-resolves entitlement/access after StoreKit has re-confirmed a purchase.
    var purchasesRestored: @MainActor @Sendable () async -> Void = {}
}

/// The tabs' long-lived view models. `MainTabView` keeps one in `@State`, and
/// the models are built on first use. A SwiftUI view initializer runs on every
/// parent update, so building them there would make and throw away four view
/// models each time.
final class MainTabModels {
    private let dependencies: RootFeatureDependencies
    private let siriContext: SiriAppContext
    private let pairingCelebrationStore: any PairingCelebrationStoring

    init(
        dependencies: RootFeatureDependencies,
        pairingCelebrationStore: any PairingCelebrationStoring,
        siriContext: SiriAppContext = .shared
    ) {
        self.dependencies = dependencies
        self.siriContext = siriContext
        self.pairingCelebrationStore = pairingCelebrationStore
    }

    lazy var dailyChallenge: DailyChallengeViewModel =
        dependencies.dailyChallengeViewModel ?? siriContext.dailyChallengeModel()
    lazy var milestone: RelationshipMilestoneViewModel =
        dependencies.milestoneViewModel ?? RelationshipMilestoneViewModel()
    lazy var memories: MemoriesViewModel =
        dependencies.memoriesViewModel ?? MemoriesViewModel()
    lazy var games: GamesViewModel =
        dependencies.gamesViewModel ?? GamesViewModel(dependencies: .live())
    lazy var hearts = HeartsViewModel()
    lazy var coupleDates = CoupleDatesViewModel()
    lazy var visits = dependencies.visitsViewModel ?? VisitsViewModel()
    lazy var stories = dependencies.storiesViewModel ?? StoriesViewModel()
    lazy var mail = dependencies.mailViewModel ?? MailViewModel()
    lazy var avatarStyling = dependencies.avatarStylingModel ?? AvatarStylingModel()
    lazy var mapTiles = dependencies.homeMapTiles ?? HomeMapTileStatus()
    lazy var search = SearchViewModel.live()
    /// The memories' comments and the stories' replies the partner wrote in and the user has not read.
    lazy var chatSummaries = ThreadChatSummaries(service: dailyChallenge.chatService)
    lazy var reactions = ReactionStore()
    lazy var topics = dependencies.topicsViewModel ?? TopicsViewModel()
    lazy var topicRounds = TopicRoundCoordinator(topics: topics, dailyChallenge: dailyChallenge)
    lazy var firstSteps = HomeFirstStepsModel(store: pairingCelebrationStore, memoryService: memories.memoryService)
    lazy var lookBack = LookBackViewModel.live(
        thumbnailLoader: dependencies.widgetHistoryThumbnailLoader
            ?? WidgetRevisionThumbnailLoader(gateway: WidgetDrawingHistoryFactory.makeGateway())
    )
    lazy var recap = dependencies.recapViewModel ?? RecapViewModel.live(thumbnailLoader: lookBack.thumbnailLoader)
    lazy var presence = dependencies.partnerPresenceModel
        ?? PartnerPresenceModel(gateway: LivePartnerPresenceGateway.make())
    lazy var partnerStatus = dependencies.partnerStatusModel ?? .live()
    private var settingsModel: SettingsViewModel?

    /// Built for the first signed-in user it is asked for, like the
    /// `SettingsView` state that held it before.
    func settings(userID: UUID?) -> SettingsViewModel {
        if let settingsModel {
            return settingsModel
        }
        let model = dependencies.settingsViewModel ?? SettingsViewModel(userID: userID?.uuidString)
        settingsModel = model
        return model
    }
}

/// The native tab bar shown once a couple is paired.
///
/// Tab selection is owned by `RootViewModel` and passed in as a binding. That lets
/// navigation intent, such as opening the widget drawing screen from the Home
/// Screen widget, select the Us tab and present its destination in one atomic
/// update, so the screen can never open hidden behind another tab. Deep links,
/// the daily answer flows, and the streak sheets live in `MainTabView+Flows.swift`.
struct MainTabView: View {
    let tabs: [MainTab]
    let identity: MainTabIdentity
    let locationMapState: CoupleMapState
    let locationViewModel: LocationMapViewModel
    let selection: Binding<MainTab>
    let widgetDrawingPresented: Binding<Bool>
    let deepLink: Binding<PaeoniaDeepLink?>
    let actions: MainTabActions
    let dependencies: RootFeatureDependencies
    /// Remembers when today's question last opened. Without it, today's question never
    /// opens by itself (`MainTabView+TodaysQuestion.swift`).
    let todaysQuestionOpenings: TodaysQuestionOpeningStore?

    @State var models: MainTabModels
    /// The tab the tab view passes through once on iPad (`MainTabView+PassThrough.swift`).
    @State var tabPassThrough = TabPassThrough.pending
    /// Home has its first layout, or stopped waiting for it (`MainTabView+PassThrough.swift`).
    @State var isHomeLayoutSettled = false
    @State var homeLayoutDeadline: ContinuousClock.Instant?
    @State var isAnswerFlowPresented = false
    /// The answer flow is up for the first day's question (`.firstDayAnswer`), with
    /// the daily challenge's `sendingGeneration` when it opened.
    @State var firstDayQuestionOpenedAt: Int?
    /// The first day ended while the tabs were up (`finishFirstDay`).
    @State var hasFinishedFirstDay = false
    /// Which card the daily answer flow should zoom out of (the Home prompt card or the
    /// Questions-tab hero card), so the cover grows from the one the user tapped.
    @State var dailyFlowSource: DailyFlowSource = .us
    @State var dailyFlowEntrance = DailyFlowEntrance.zoom
    /// Streak-restore offer opened from the streak badge when a lost streak can still
    /// be bought back, outside the answer flow.
    @State var showStreakRestore = false
    /// Read-only streak detail sheet, opened by tapping the streak badge while the
    /// streak is healthy (nothing to restore).
    @State var showStreakDetail = false
    /// The Search sheet, opened from the search button in a tab's navigation bar.
    @State var isSearchPresented = false
    /// The sheet about what the partner has right now, opened from their floating avatar.
    @State var isPartnerStatusPresented = false
    /// A `paeonia://call` deep link waiting for `CallOverlayHost` to open the full call screen.
    @State var pendingCallDeepLink: CallDeepLink?
    /// Until when a notification tap waits for the sheets it closed to leave the screen.
    @State var modalsLeaveBy: ContinuousClock.Instant?
    /// The link the app opened with, or none, has opened what it leads to.
    @State var launchLinkOpened = false
    /// The streak moment: once per counted day on this phone, with a milestone or a free
    /// save in its own words. The streak badge replays a milestone for the rest of that day.
    @State var streakMilestone: StreakMilestoneMoment?
    /// The Questions-tab single-question partner-answer flow. The tapped question drives
    /// presentation and is the card the cover zooms out of.
    @State var partnerAnswerQuestion: DailyChallengeQuestion?
    /// The answer flow for a question's row was opened from a locked row on the Home
    /// card, so it zooms out of that row and not out of the Questions tab list.
    @State var partnerAnswerOpenedFromHome = false
    /// Questions to scroll to and briefly highlight, after a notification deep link
    /// or a button that sends the user to the questions the partner answered.
    @State var focusedDailyQuestionIDs: [UUID] = []
    @State var dailyChatQuestion: DailyChallengeQuestion?
    @State var requestedConversationID: UUID?
    /// Asks the Questions tab to open the couple chat, for its push and deep link.
    @State var isCoupleChatRequested = false
    /// The couple chat is open over the tabs, pulled in from the right edge.
    @State var isCoupleChatSlidOver = false
    /// Counts the taps on the Just us button that start the swipe lesson (`tapJustUsButton`).
    @State var justUsLessons = 0
    /// What the Questions tab has pushed: the Topics shelf, a topic and a topic question's chat.
    @State var questionsPath: [QuestionsDestination] = []
    /// Hides the tab bar from a topic while its question's chat opens and while it shows.
    @State var isOpeningTopicChat = false
    /// The private topic the person tapped before saying yes to private topics.
    @State var privateTopicAwaitingConsent: TopicSummary?
    /// The Memories tab's stack, so the Home look-back card can open a memory in it.
    @State var memoriesPath: [MemoriesDestination] = []
    /// The drawing history, opened from the Home look-back card.
    @State var isLookBackDrawingHistoryPresented = false
    @State var lookBackDrawingRevisionID: UUID?
    /// True after the person sends a drawing on this visit, so closing the canvas
    /// can show the permission primer.
    @State var didSendWidgetDrawing = false
    /// The photo screen, pushed on the Us tab from its photo row or by `paeonia://widget/photo`.
    @State var isWidgetPhotoPresented = false
    /// Where the tab bar sits, which decides whether a game hides it (`MainTabView+Tabs.swift`).
    @State var tabBarPlacement: TabBarPlacement?
    /// What the Games tab has open. A notification about a game sets it.
    @State var gamesPath: [GamesDestination] = []
    @State var gameChatDestination: GameChatDestination?
    /// A game chat opened from a game screen, shown as a sheet over the game.
    @State var gameChatSheet: GameChatDestination?
    /// A game chat opened from another tab while the switch to Games still waits. It opens
    /// over the game once the tab is on screen.
    @State var pendingGameChatSheet: GameChatDestination?
    @State var openingGameChatID: UUID?
    @State var gameChatReturn = GameChatReturnTransition()
    @State var visibleChatSubject: ThreadChatSubject?
    @State var messageNoticeStartedAt = Date()
    /// The time the Us tab badge counts unseen stories at. It moves forward when the
    /// stories change and when an unseen story leaves Home.
    @State var storyBadgeDate = Date()
    @State var todaysQuestionVisit = TodaysQuestionVisit.starting
    @State var launchScreenHold: LaunchScreenHold
    @State var launchScreenGaveWay = false
    /// Today's question opened in place and is still being read or made.
    @State var isLoadingQuestionInPlace = false
    @State var profileTabIcon: MainTabProfileIcon?
    @Namespace var zoomNamespace
    @Environment(PaeoniaBannerCenter.self) var bannerCenter
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) var voiceOverEnabled
    @Environment(\.accessibilitySwitchControlEnabled) var switchControlEnabled
    @Environment(\.scenePhase) var scenePhase
    @Environment(\.profilePhotoImageProvider) var environmentPhotoProvider
    @Environment(\.homeIsCovered) var rootCoversHome
    @Environment(CallCenter.self) var callCenter: CallCenter?
    /// False while the cold-launch intro still covers the app. The streak milestone
    /// moment waits for it.
    @Environment(\.launchIntroComplete) var launchIntroComplete
    @Environment(\.launchContentRevealed) var launchContentRevealed
    @Environment(\.launchOverlayShowing) var launchOverlayShowing

    init(
        tabs: [MainTab] = MainTab.allCases,
        identity: MainTabIdentity,
        locationMapState: CoupleMapState,
        locationViewModel: LocationMapViewModel,
        selection: Binding<MainTab>,
        widgetDrawingPresented: Binding<Bool>,
        deepLink: Binding<PaeoniaDeepLink?> = .constant(nil),
        actions: MainTabActions = MainTabActions(),
        dependencies: RootFeatureDependencies? = nil,
        pairingCelebrationStore: (any PairingCelebrationStoring)? = nil,
        todaysQuestionOpenings: TodaysQuestionOpeningStore? = nil,
        opensUnderLaunchScreen: Bool = false
    ) {
        let dependencies = dependencies ?? RootFeatureDependencies()
        self.tabs = tabs
        self.identity = identity
        self.locationMapState = locationMapState
        self.locationViewModel = locationViewModel
        self.selection = selection
        self.widgetDrawingPresented = widgetDrawingPresented
        self.deepLink = deepLink
        self.actions = actions
        self.dependencies = dependencies
        self.todaysQuestionOpenings = todaysQuestionOpenings
        _launchScreenHold = State(
            initialValue: opensUnderLaunchScreen && todaysQuestionOpenings != nil ? .holding : .done
        )
        _models = State(
            initialValue: MainTabModels(
                dependencies: dependencies,
                pairingCelebrationStore: pairingCelebrationStore ?? UserDefaultsPairingCelebrationStore.shared
            )
        )
    }

    var dailyChallengeViewModel: DailyChallengeViewModel { models.dailyChallenge }
    var milestoneViewModel: RelationshipMilestoneViewModel { models.milestone }
    var memoriesViewModel: MemoriesViewModel { models.memories }
    var gamesViewModel: GamesViewModel { models.games }
    var lookBackViewModel: LookBackViewModel { models.lookBack }
    var heartsViewModel: HeartsViewModel { models.hearts }
    var coupleDatesViewModel: CoupleDatesViewModel { models.coupleDates }
    /// The stars on questions, answers, drawings and finished games. One store for the whole app.
    var favoritesStore: FavoritesStore { .shared }
    var storiesViewModel: StoriesViewModel { models.stories }
    var chatSummaries: ThreadChatSummaries { models.chatSummaries }
    var reactionStore: ReactionStore { models.reactions }
    var topicsViewModel: TopicsViewModel { models.topics }
    var firstStepsModel: HomeFirstStepsModel { models.firstSteps }

    var body: some View {
        tellingRouterTheScreen(on: runningPresence(on: openingTodaysQuestion(on: presentingSearch(
            on: presentingTopicRounds(on: presentingDailyFlows(on: followingFirstSteps(on: tabContent)))))))
            // Outside the covers and sheets, so the Home drawing, the story viewer and every game
            // screen can show and take reactions.
            .environment(reactionStore)
            .visitsLifecycle(models.visits, ownerUserID: identity.currentUserID, sync: actions.syncAfterLocalChange)
            .environment(\.avatarStyling, models.avatarStyling)
            .onChange(of: identity.avatarDecorations, initial: true) { _, decorations in
                models.avatarStyling.update(decorations)
            }
            // Memory comments and story replies open as chats from their own screens.
            .environment(\.threadChatContext, threadChatContext)
            .onChange(of: chatSummaries.summaries) { old, new in
                announcePartnerMessage(previous: old, current: new)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .active { messageNoticeStartedAt = Date() }
            }
            .onChange(of: identity.currentUserID) { _, _ in
                resetGameChatNavigation()
            }
            .onChange(of: identity.coupleID) { _, _ in
                resetGameChatNavigation()
            }
            .task(id: introGatedLoadKey) {
                guard introGatedLoadKey.introComplete else { return }
                await chatSummaries.observe(ownerUserID: identity.currentUserID)
            }
            .liveFeedDemand(
                visibleTab: selection.wrappedValue,
                partnerGames: gamesViewModel.partnerGameKinds,
                retainedGames: retainedGameKinds
            )
    }

    /// The partner as their card in Contacts shows them. Nil until their name has loaded.
    private var contactPartner: PartnerContact.Partner? {
        guard let userID = identity.partnerUserID, let name = identity.partnerDisplayName else { return nil }
        return PartnerContact.Partner(userID: userID, name: name, photoAssetID: identity.partnerProfilePhotoAssetID)
    }

    private var tabContent: some View {
        tabsUnderOverlays
        .tint(.paeoniaAccentPrimary)
        .modifier(PartnerContactFollowing(partner: contactPartner))
        .task(id: profileTabIconSource) { await loadProfileTabIcon(profileTabIconSource) }
        // Key the load on the signed-in user alone. The partner id, display names,
        // and profile photos all populate/refresh shortly after launch; if they were
        // in this id, every one of those changes would cancel and restart the task,
        // killing an in-flight question fetch with URLError.cancelled. Cosmetic
        // identity instead flows through refreshParticipants below, which never
        // reloads. See the `.task(id:)` note in docs/ios/architecture.md.
        .task(id: identity.currentUserID) {
            dailyChallengeViewModel.setLocalChangeSyncHandler(actions.syncAfterLocalChange)
            await dailyChallengeViewModel.configure(participants: dailyChallengeParticipants)
        }
        .onChange(of: dailyChallengeParticipants) { _, participants in
            dailyChallengeViewModel.refreshParticipants(participants)
        }
        // Topics answer through the daily challenge, so it is attached first. Only
        // the Questions tab shows them, so they wait for the intro.
        .task(id: introGatedLoadKey) {
            guard introGatedLoadKey.introComplete else { return }
            topicsViewModel.attach(dailyChallenge: dailyChallengeViewModel)
            await topicsViewModel.configure(currentUserID: identity.currentUserID, coupleID: identity.coupleID)
        }
        .onChange(of: identity.coupleID) { _, coupleID in
            // Before the intro ends, the deferred load above reads the couple itself.
            guard launchIntroComplete else { return }
            Task { await topicsViewModel.configure(currentUserID: identity.currentUserID, coupleID: coupleID) }
        }
        // A partner message in a topic question's chat brings the question back to
        // the Questions tab's list, so its topic is followed.
        .onChange(of: dailyChallengeViewModel.unreadChats.compactMap(\.topicKey)) {
            topicsViewModel.followWaitingTopics()
        }
        // The Games tab's badge needs the game state before the tab is opened, so
        // the tab bar loads and follows it once the intro has ended.
        .task(id: introGatedLoadKey) {
            guard introGatedLoadKey.introComplete else { return }
            gamesViewModel.configure(participants: gamesParticipants)
            await gamesViewModel.load()
        }
        .task(id: introGatedLoadKey) {
            guard introGatedLoadKey.introComplete else { return }
            await gamesViewModel.observeStoreChanges()
        }
        // Names, photos and the couple arrive after launch. They never reload the games.
        .onChange(of: gamesParticipants) { _, participants in gamesViewModel.configure(participants: participants) }
        .task(id: identity.currentUserID) {
            // A closure literal, because the stored value read out of the non-Sendable
            // MainTabActions counts as non-Sendable here.
            gamesViewModel.setLocalChangeSyncHandler { await actions.syncAfterLocalChange() }
        }
        .task(id: identity.currentUserID) {
            heartsViewModel.setSyncAfterLocalChange { await actions.syncAfterLocalChange() }
        }
        .task(id: identity.currentUserID) {
            milestoneViewModel.setSyncAfterLocalChange(actions.syncAfterLocalChange)
            await milestoneViewModel.configure(
                ownerUserID: identity.currentUserID,
                serverStartedOn: identity.relationshipStartedOn
            )
        }
        .task(id: identity.currentUserID) {
            coupleDatesViewModel.setSyncAfterLocalChange { await actions.syncAfterLocalChange() }
            await coupleDatesViewModel.configure(ownerUserID: identity.currentUserID)
            await coupleDatesViewModel.observeStoreChanges()
        }
        .onChange(of: coupleDatesViewModel.error) { _, error in
            guard let error else { return }
            bannerCenter.show(.error(message: error.message))
            coupleDatesViewModel.clearError()
        }
        .task(id: introGatedLoadKey) {
            guard introGatedLoadKey.introComplete else { return }
            favoritesStore.setLocalChangeSyncHandler { await actions.syncAfterLocalChange() }
            await favoritesStore.configure(ownerUserID: identity.currentUserID)
            await favoritesStore.observeStoreChanges()
        }
        .onChange(of: favoritesStore.notice) { _, notice in
            guard let notice else { return }
            bannerCenter.show(notice.banner)
            favoritesStore.clearNotice()
        }
        // Access was settled before this screen showed, so Spotlight catches up after launch intro.
        .task(id: introGatedLoadKey) {
            guard introGatedLoadKey.introComplete else { return }
            await SiriEntityIndexer.shared.refresh()
        }
        // The Memories tab and the memory chats on the Questions tab both read the memories.
        .task(id: identity.currentUserID) {
            memoriesViewModel.setLocalChangeSyncHandler(actions.syncAfterLocalChange)
            await memoriesViewModel.configure(currentUserID: identity.currentUserID, coupleID: identity.coupleID)
            await memoriesViewModel.observeStoreChanges()
        }
        .task(id: identity.currentUserID) {
            storiesViewModel.setSyncAfterLocalChange { await actions.syncAfterLocalChange() }
            await storiesViewModel.configure(ownerUserID: identity.currentUserID, coupleID: identity.coupleID)
            await storiesViewModel.observeStoreChanges()
        }
        .mailLifecycle(models.mail, ownerUserID: identity.currentUserID, coupleID: identity.coupleID)
        .onChange(of: identity.coupleID) { _, coupleID in
            storiesViewModel.updateCoupleID(coupleID)
            memoriesViewModel.updateContext(coupleID: coupleID)
        }
        .task(id: introGatedLoadKey) {
            guard introGatedLoadKey.introComplete else { return }
            await reactionStore.configure(ownerUserID: identity.currentUserID, partnerName: reactionPartnerName)
            await reactionStore.observeStoreChanges()
        }
        .onChange(of: reactionPartnerName) { _, name in
            reactionStore.updatePartnerName(name)
        }
        .task(id: StoryBadgeKey(stories: storiesViewModel.stories, partner: identity.partnerUserID)) {
            await refreshStoryBadge()
        }
        .onChange(of: storiesViewModel.refusedPostID) { _, id in
            guard let id else { return }
            bannerCenter.show(PaeoniaBannerContent(
                style: .error,
                message: storiesViewModel.postUnconfirmed
                    ? String(localized: .storiesErrorPostUnconfirmed)
                    : String(localized: .storiesErrorPostRefused),
                action: {
                    Task {
                        guard storiesViewModel.refusedPostID == id else { return }
                        await storiesViewModel.retryRefusedPost()
                    }
                },
                timing: .untilDismissed
            ))
        }
        .onChange(of: storiesViewModel.error) { _, error in
            guard let error else { return }
            bannerCenter.show(.error(message: error.message))
            storiesViewModel.clearError()
        }
        .onChange(of: identity.relationshipStartedOn) { _, startedOn in
            milestoneViewModel.refreshServerStartedOn(startedOn)
        }
        .onChange(of: milestoneViewModel.error) { _, error in
            guard let error else { return }
            bannerCenter.show(.error(message: error.message))
            milestoneViewModel.clearError()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                Task { await milestoneViewModel.retryPendingChangeIfNeeded() }
            }
        }
        .task(id: deepLink.wrappedValue) {
            await handleDeepLink(deepLink.wrappedValue)
            if !Task.isCancelled { launchLinkOpened = true }
        }
    }

    /// The loads that only the other tabs and small badges need start once the cold
    /// launch intro has ended, so Home's first build has the main thread to itself.
    private var introGatedLoadKey: IntroGatedLoadKey {
        IntroGatedLoadKey(userID: identity.currentUserID, introComplete: launchIntroComplete)
    }

    /// The partner's name in the words that say who reacted.
    var reactionPartnerName: String {
        identity.partnerDisplayName?.trimmedNonEmpty ?? String(localized: .pairingCelebrationPartnerName)
    }

    /// Both partners' identity, used by the daily challenge to label partner-choice
    /// answers. A change of signed-in user reloads; a partner name change just
    /// relabels.
    var dailyChallengeParticipants: DailyChallengeParticipants {
        DailyChallengeParticipants(
            currentUserID: identity.currentUserID,
            currentDisplayName: identity.currentDisplayName,
            currentProfilePhotoAssetID: identity.currentProfilePhotoAssetID,
            partnerUserID: identity.partnerUserID,
            partnerDisplayName: identity.partnerDisplayName,
            partnerProfilePhotoAssetID: identity.partnerProfilePhotoAssetID
        )
    }
}

extension MainTabView {
    /// A sheet or full-screen cover from this screen is up, or the couple chat covers the
    /// tabs. A new sheet would not show over a sheet and would interrupt the chat, so a
    /// moment that opens by itself waits while this is true. Add every new sheet or cover here,
    /// and to `closeModals(hiding:)`, which closes them for a notification tap.
    var isModalOpen: Bool {
        isAnswerFlowPresented
            || partnerAnswerQuestion != nil
            || models.topicRounds.isPresenting
            || showStreakRestore
            || showStreakDetail
            || streakMilestone != nil
            || isSearchPresented
            || isPartnerStatusPresented
            || gameChatSheet != nil
            || isLookBackDrawingHistoryPresented
            || models.recap.presented != nil
            || isCoupleChatSlidOver
    }

    /// A swipe in from the right edge opens the couple chat everywhere but in a chat, whose
    /// rows swipe left. Over a game or the drawing screen it leaves them as they are, so the
    /// person comes back to the same turn or the same stroke.
    var allowsCoupleChatSwipe: Bool {
        visibleChatSubject == nil && !gameChatReturn.isPending
    }

    /// Home is in front with nothing over it, so the couple chat may peek in from the edge to
    /// show its swipe. Games show their own chat's swipe.
    var coupleChatPeekIsWelcome: Bool {
        selection.wrappedValue == .us && !widgetDrawingPresented.wrappedValue && coupleChatPartnerPeekIsWelcome
    }

    /// Nothing is over the tabs, so the couple chat may peek in from the edge on any of them when the
    /// partner opens it.
    var coupleChatPartnerPeekIsWelcome: Bool {
        !isModalOpen && launchIntroComplete && scenePhase == .active
    }

    /// The game currently in front on the Games tab, if any.
    var openGameKind: GameKind? {
        selection.wrappedValue == .games ? gamesPath.last?.gameKind : nil
    }

    /// The Games tab is in front on a game with nothing over it, so that game's chat may peek up
    /// under it when the partner opens it.
    var gameChatPartnerPeekIsWelcome: Bool {
        openGameKind != nil && !gameChatIsOpen && coupleChatPartnerPeekIsWelcome
    }
}

#if DEBUG
#Preview {
    MainTabView(
        identity: MainTabIdentity(
            currentUserID: UUID(uuidString: "11111111-1111-1111-1111-111111111111"),
            currentDisplayName: "Hjalmar",
            partnerUserID: UUID(uuidString: "22222222-2222-2222-2222-222222222222"),
            partnerName: PartnerName(accountName: "Oda", nickname: nil),
            coupleID: UUID(uuidString: "33333333-3333-3333-3333-333333333333"),
            relationshipStartedOn: "2026-01-08"
        ),
        locationMapState: .partnerUnknown(.notSharing),
        locationViewModel: LocationMapViewModel(),
        selection: .constant(.us),
        widgetDrawingPresented: .constant(false)
    )
    .environment(PaeoniaBannerCenter())
    .preferredColorScheme(.dark)
}
#endif
