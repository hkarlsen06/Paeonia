#if DEBUG
  import Foundation
  import SwiftUI

  /// Interactive, entirely local app journey driven through the production root.
  /// External systems are replaced, while routing and feature views stay real.
  @MainActor
  struct DeveloperLocalFlowHost: View {
    @State private var links: PaeoniaAppLinks
    @State private var environment: DeveloperLocalFlowEnvironment
    private let partnerWritesAfter: Duration?
    private let partnerMovesAfter: Duration?
    private let partnerNews: DeveloperPartnerNews?
    private let presence: PartnerPresenceModel?
    private let invitationSample: String?

    /// `gameConversation` is a game scenario. The Games tab then shows its state, and game
    /// chats work. `coupleCalls` puts call rows, a call card or asks to talk in "Just us".
    /// `callPartner` makes the phone buttons call a partner who answers, and the finished call
    /// lands in "Just us" (`DeveloperAnsweringCallEngine`). With `.callsIn` the partner also calls.
    /// `launchLink` opens when the flow starts, unless the app was launched with one. `presence`
    /// puts the partner's avatar over the app (`DeveloperPresenceFixture`). That long after
    /// the avatar shows, `partnerWritesAfter`, the partner writes in the game's chat. That long after
    /// the games are first read, `partnerMovesAfter`, the partner moves in the scenario's board game.
    /// `partnerNews` is what the partner does once the app is paired.
    /// `topics` is the topics with their questions, which the flow reads instead of the server's.
    /// With `exchange`, today's question is answered and its chat works.
    /// `waitingLetter` is the letter this person wrote before their partner joined.
    /// `visits` is the visits this phone has, and what it remembers about them.
    /// `storyChat` is a chat about a story, which the story viewer then opens.
    init(seed: DeveloperLocalFlowSeed, homeLaunch: DeveloperHomeLaunchTiming? = nil,
         gameConversation: DeveloperScenario? = nil, finishedGameRuns: Bool = false,
         coupleCalls: DeveloperCallFixture.CoupleChatKind? = nil,
         callPartner: DeveloperCallPartner? = nil, launchLink: String? = nil,
         avatarStories: StoryRingState? = nil, mapTiles: DeveloperHomeMapTiles = .live,
         mail: DeveloperMailSeed = .none, presence: PartnerPresenceModel? = nil, topics: TopicsViewModel? = nil,
         partnerStatus: PartnerStatusReading = DeveloperPartnerStatusFixture.shared,
         partnerWritesAfter: Duration? = nil, partnerMovesAfter: Duration? = nil,
         partnerNews: DeveloperPartnerNews? = nil, exchange: DeveloperDailyExchange? = nil,
         waitingLetter: DeveloperWaitingLetterSeed = .empty, visits: VisitsLocalState? = nil,
         storyChat: DeveloperStoryChatGateway? = nil) {
      self.partnerWritesAfter = partnerWritesAfter
      invitationSample = PairingInvitationSample.scan(for: seed)
      self.partnerMovesAfter = partnerMovesAfter
      self.partnerNews = partnerNews
      self.presence = presence
      // A link the app was launched with, such as a push tapped while the app was not running.
      let launch = ProcessInfo.processInfo.environment["PAEONIA_LAUNCH_LINK"] ?? launchLink
      _links = State(initialValue: PaeoniaAppLinks(opening: launch.flatMap(URL.init(string:))))
      _environment = State(
        initialValue: DeveloperLocalFlowEnvironment(
          seed: seed, homeLaunch: homeLaunch, gameConversation: gameConversation,
          finishedGameRuns: finishedGameRuns, coupleCalls: coupleCalls, callPartner: callPartner,
          avatarStories: avatarStories, mapTiles: mapTiles, mail: mail, presence: presence,
          partnerStatus: partnerStatus, topics: topics, exchange: exchange, waitingLetter: waitingLetter,
          visits: visits, storyChat: storyChat))
    }

    var body: some View {
      RootView(
        deepLink: $links.deepLink,
        inviteDelivery: $links.invites,
        viewModel: environment.rootViewModel,
        locationViewModel: environment.locationViewModel,
        appleSignInProvider: environment.appleSignInProvider,
        widgetCanvasSync: NoOpWidgetCanvasSync(),
        pushAuthorization: DeveloperScenarioPushAuthorization(denied: false),
        pushPermissionPrimerStore: DeveloperLocalFlowPrimerStore(),
        locationSharingPrimerStore: DeveloperLocalFlowLocationPrimerStore(),
        widgetPushRegistration: NoOpWidgetPushRegistration(),
        partnerAvatarSharing: DeveloperLocalFlowPartnerAvatarSharing(),
        featureDependencies: environment.featureDependencies,
        allowsSystemIntegrations: false
      )
      .onOpenURL { links.openLocalTestInvite($0) }
      .environment(\.encryptionCameraEnabled, false)
      .environment(\.invitationSampleScan, invitationSample)
      .environment(\.profilePhotoImageProvider, DeveloperAvatarPhotoProvider())
      .environment(\.attachmentImageProvider, DeveloperAttachmentPhotos())
      .environment(\.mediaAlternativeEditingService, environment.mediaAlternativeEditingService)
      .environment(\.homeWidgetPreviewLoader, environment.homeDrawing?.loader ?? HomeWidgetPreviewLoader())
      .modifier(DeveloperLocalFlowCalls(center: environment.callCenter))
      .onChange(of: links.invites.pending) { old, _ in old?.discard() }
      .onOpenURL { links.open($0) }
      .onChange(of: CameraOpenRequests.shared.isWaiting, initial: true) { _, isWaiting in
        guard isWaiting else { return }
        CameraOpenRequests.shared.take()
        links.deepLink = .camera
      }
      // A tapped banner or notification routes here, as `PaeoniaApp` routes it to the production root.
      .onChange(of: PaeoniaNotificationRouter.shared.pendingDeepLink) { _, link in
        if let link { links.deepLink = link }
      }
      .task {
        guard let partnerWritesAfter, let presence, let gameFlow = environment.gameConversationFlow else { return }
        while !presence.isShown, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: partnerWritesAfter)
        guard !Task.isCancelled else { return }
        await gameFlow.receivePartnerMessage()
      }
      .task {
        guard let partnerMovesAfter, let gameFlow = environment.gameConversationFlow else { return }
        while gameFlow.games.needs == nil, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: partnerMovesAfter)
        guard !Task.isCancelled else { return }
        await gameFlow.playPartnerBoardMove()
      }
      .task {
        guard let partnerNews else { return }
        while environment.rootViewModel.state != .paired, !Task.isCancelled {
          try? await Task.sleep(for: .milliseconds(200))
        }
        await environment.happen(partnerNews)
      }
      .task { await environment.exchangeFlow?.run() }
      .task { await environment.landLaterAnswer() }
      .task { await DeveloperPartnerJoin.shared.run(environment.featureDependencies, environment.partnerJoins) }
      .overlay(alignment: .topTrailing) {
        if let gameFlow = environment.gameConversationFlow,
           UserDefaults.standard.bool(forKey: "paeonia-game-chat-test-events") {
          VStack(spacing: PaeoniaSpacing.space8) {
            // A sheet covers these buttons, so this one delivers after the chat sheet opens.
            receiveButton("Receive game message later", systemImage: "clock.badge", id: "receiveLater") {
              try? await Task.sleep(for: .seconds(4))
              await gameFlow.receivePartnerMessage()
            }
            receiveButton("Receive game message", systemImage: "envelope.badge.fill", id: "receive") {
              await gameFlow.receivePartnerMessage()
            }
            receiveButton("Partner opens the game chat and types", systemImage: "ellipsis.bubble",
                          id: "partnerInChat") {
              await gameFlow.playPartnerInChat()
            }
          }
          .padding(.trailing, PaeoniaSpacing.space8)
          .padding(.top, 80)
        }
      }
      .task(id: environment.rootViewModel.state) {
        guard environment.rootViewModel.state == .paired else {
          await environment.homeDrawing?.syncWhileApart()
          return
        }
        await environment.prepareHomeLaunch()
      }
    }

    private func receiveButton(
      _ label: String, systemImage: String, id: String, action: @escaping @MainActor () async -> Void
    ) -> some View {
      Button {
        Task { await action() }
      } label: {
        Image(systemName: systemImage)
          .frame(width: 44, height: 44)
      }
      .foregroundStyle(.paeoniaTextPrimary)
      .background(.paeoniaSurfacePrimary, in: Circle())
      .accessibilityLabel(label)
      .accessibilityIdentifier("developer.gameChat.\(id)")
    }
  }

  nonisolated enum DeveloperLocalFlowSeed: String, Sendable {
    case fresh, onboarding, paywall, pairing
    /// On the paywall, with an offer code redeemed in the App Store before the app opened.
    case redeemedCode
    /// Unpaired, and a former partner used the invite and asked to bring back what they had.
    case restoreRequested
    case paired
  }

  @MainActor
  final class DeveloperLocalFlowEnvironment {
    let rootViewModel: RootViewModel
    let locationViewModel: LocationMapViewModel
    let appleSignInProvider = DeveloperLocalFlowAppleSignInProvider()
    let featureDependencies: RootFeatureDependencies
    let gameConversationFlow: DeveloperGameConversationFlow?
    let exchangeFlow: DeveloperDailyExchangeFlow?
    let callCenter: CallCenter?
    let mediaAlternativeEditingService: MediaAlternativeEditingService
    let homeDrawing: DeveloperHomeDrawing?
    private let store: DeveloperLocalFlowStore
    private let homeLaunch: DeveloperHomeLaunchTiming?
    private let dailyService: DeveloperDailyChallengeService
    private let dailyViewModel: DailyChallengeViewModel
    private let storiesCache: DeveloperAvatarStoriesCache?
    private let visibilityStore = InMemoryLocationVisibilityRepository()
    private let arrivals = DeveloperHomeLaunchArrivals()
    private let ownLocationStore = InMemoryOwnLocationSnapshotRepository()

    // This is the single Debug composition boundary for the full local app graph.
    // swiftlint:disable:next function_body_length
    init(seed: DeveloperLocalFlowSeed, homeLaunch: DeveloperHomeLaunchTiming?, gameConversation: DeveloperScenario?,
         finishedGameRuns: Bool, coupleCalls: DeveloperCallFixture.CoupleChatKind?, callPartner: DeveloperCallPartner?,
         avatarStories: StoryRingState?,
         mapTiles: DeveloperHomeMapTiles, mail: DeveloperMailSeed, presence: PartnerPresenceModel?,
         partnerStatus: PartnerStatusReading, topics: TopicsViewModel?, exchange: DeveloperDailyExchange?,
         waitingLetter: DeveloperWaitingLetterSeed, visits seededVisits: VisitsLocalState?,
         storyChat: DeveloperStoryChatGateway?) {
      self.homeLaunch = homeLaunch
      homeDrawing = homeLaunch?.drawing == nil ? nil : DeveloperHomeDrawing()
      let store = DeveloperLocalFlowStore(seed: seed, avatarScenario: avatarStories != nil || exchange != nil)
      self.store = store
      let authService = DeveloperLocalFlowAuthService(store: store)
      let accessService = DeveloperLocalFlowAccessService(store: store)
      let pairingService = DeveloperLocalFlowPairingService(store: store)
      // A reply has to come after the answers, so today's exchange runs on the real clock.
      let operationProvider = exchange == nil
        ? DeveloperScenarioOperationProvider() : DeveloperScenarioOperationProvider(now: { .now })
      let inviteStore = DeveloperScenarioInviteStore(invite: waitingLetter.keptInvite)
      let pendingOperationStore = InMemoryPendingSyncOperationRepository()
      let avatar = avatarStories.map { DeveloperAvatarFixture.storyDependencies($0) }
      storiesCache = avatar?.cache
      mediaAlternativeEditingService = MediaAlternativeEditingService(
        pending: pendingOperationStore,
        cache: MediaAlternativeCacheUpdater(
          chat: InMemoryThreadChatCache(), stories: avatar?.cache ?? DeveloperAvatarStoriesCache(StoriesSnapshot()),
          daily: DeveloperLocalFlowSnapshotCache()
        )
      )
      let gameFlow = gameConversation.map {
        DeveloperGameConversationFlow(
          pending: pendingOperationStore, games: $0, finishedGameRuns: finishedGameRuns, coupleCalls: coupleCalls)
      }
      gameConversationFlow = gameFlow
      let exchangeFlow = exchange.map { DeveloperDailyExchangeFlow($0, pending: pendingOperationStore) }
      self.exchangeFlow = exchangeFlow
      callCenter = callPartner.map { partner in
        DeveloperAnsweringCallEngine.center(partner: partner) { await gameFlow?.recordCall($0) }
      }
      let accessSnapshotStore = InMemoryAccessSyncSnapshotRepository()
      let storeKitService = DeveloperScenarioStoreKitService()
      let widgetCanvasService = DeveloperWidgetCanvasService()
      // The first drawing's "not sent yet" markers: the welcome flow's before sign-in,
      // and the widget's, which the invite screen sends from. Every local flow starts
      // without them.
      let welcomePendingUploads = WidgetPendingUploadStore(
        defaults: DeveloperInviterFixture.defaults,
        key: WelcomeDrawingStorage.pendingUploadKey
      )
      welcomePendingUploads.clearAll()
      let pendingUploads = WidgetPendingUploadStore(defaults: DeveloperInviterFixture.defaults)
      pendingUploads.clearAll()
      let firstDayStartedOnQueue = FirstDayStartedOnQueue(
        pendingOperationStore: pendingOperationStore,
        operationProvider: operationProvider
      )

      let syncService: any PaeoniaSyncing = gameFlow?.sync ?? exchangeFlow?.sync ?? DeveloperLocalFlowSyncService()
      rootViewModel = RootViewModel(
        syncService: syncService,
        authService: authService,
        accessRouteService: accessService,
        accessSnapshotStore: accessSnapshotStore,
        // This flow's server pairs as soon as the root has an invitation. A kept one still waits, and
        // so does one whose partner joins when `DeveloperPartnerJoin` says.
        inviteStore: waitingLetter.keptInvite == nil && DeveloperPartnerJoin.shared.keyCheck == nil
          ? inviteStore : DeveloperScenarioInviteStore(),
        // A former partner asking to come back means this phone already went through
        // the old couple's first day.
        pairingCelebrationStore: DeveloperLocalFlowCelebrationStore(
          firstSteps: homeLaunch?.firstSteps ?? (seed == .restoreRequested ? HomeFirstStepsProgress(isClosed: true)
            : seed == .paired ? HomeFirstStepsProgress(doneSteps: [.game, .topic]) : nil),
          awaitsFirstFlower: exchange == .firstSeal, hasDeferredGift: homeLaunch?.hasDeferredGift == true
        ),
        systemSideEffects: NoOpRootSystemSideEffects(),
        welcomeFlow: WelcomeFlowModel(
          store: InMemoryWelcomeFlowStore(),
          canvas: DeveloperWidgetCanvasService(),
          pendingUploads: welcomePendingUploads,
          widgetCanvas: widgetCanvasService,
          widgetPendingUploads: pendingUploads,
          startDateQueue: firstDayStartedOnQueue
        )
      )

      locationViewModel = LocationMapViewModel(
        visibilityStore: visibilityStore,
        ownLocationStore: ownLocationStore,
        pendingOperationStore: pendingOperationStore,
        operationProvider: operationProvider,
        locationCapture: DeveloperLocalFlowLocationCapture()
      )

      let paywallViewModel = PaywallViewModel(
        userID: DeveloperScenarioFixture.currentUserID.uuidString,
        storeKitService: storeKitService,
        claims: seed == .redeemedCode ? DeveloperSubscriptionClaims(store: store) : nil,
        pairingService: pairingService,
        operationProvider: operationProvider
      )
      let pairingViewModel = PairingInviteViewModel(
        userID: DeveloperScenarioFixture.currentUserID.uuidString,
        pairingService: pairingService,
        operationProvider: operationProvider,
        inviteStore: inviteStore,
        now: { DeveloperScenarioFixture.now }
      )
      let dailyService = DeveloperDailyChallengeService(
        mode: homeLaunch.map { $0.questionIsAnswered ? .homeLaunchAnswered : .homeLaunch } ?? .unanswered,
        pendingOperationStore: pendingOperationStore,
        initialLoadDelay: homeLaunch?.question ?? .zero,
        today: exchangeFlow?.today
      )
      self.dailyService = dailyService
      let dailyViewModel = DailyChallengeViewModel(
        service: dailyService,
        operationProvider: operationProvider,
        draftStore: DeveloperLocalFlowDailyDraftStore(),
        mediaDraftStore: DeveloperLocalFlowMediaDraftStore(),
        pendingOperationStore: pendingOperationStore,
        snapshotCache: DeveloperLocalFlowSnapshotCache(),
        chatService: gameFlow?.chat ?? exchangeFlow?.chat ?? storyChat?.service(pending: pendingOperationStore),
        now: { DeveloperScenarioFixture.now }
      )
      self.dailyViewModel = dailyViewModel
      let milestoneViewModel = RelationshipMilestoneViewModel(
        dataService: DeveloperDelayedStartedOnService(
          base: RelationshipStartedOnDataService(
            accessSnapshotStore: accessSnapshotStore,
            pendingOperationStore: pendingOperationStore
          ),
          delay: homeLaunch?.calendar ?? .zero
        ),
        operationProvider: operationProvider
      )
      let memoryRecords = ProcessInfo.processInfo.arguments.contains("-paeonia-scenario-first-memory")
        ? [] : DeveloperScenarioFixture.memoryRecords()
      let memoriesViewModel = MemoriesViewModel(
        memoryService: DeveloperScenarioMemoryDataService(records: memoryRecords),
        operationProvider: operationProvider,
        mediaImageCache: nil,
        draftStore: DeveloperLocalFlowMemoryDraftStore()
      )
      let visits = ProcessInfo.processInfo.arguments.contains("-paeonia-scenario-visit-ended")
        ? DeveloperVisitsFixture.planned(from: -5, through: -2, id: DeveloperVisitsFixture.endedVisitID)
        : CoupleVisits()
      let settingsViewModel = SettingsViewModel(
        preferences: DeveloperNotificationPreferences(),
        authorization: DeveloperScenarioPushAuthorization(denied: false),
        pairingService: pairingService,
        operationProvider: operationProvider,
        userID: DeveloperScenarioFixture.currentUserID.uuidString,
        storeKitService: storeKitService,
        loadAccessSnapshot: { DeveloperScenarioFixture.subscriptionSnapshot }
      )
      let widgetDrawingViewModel = WidgetDrawingViewModel(
        authorName: "Alex",
        service: widgetCanvasService,
        uploader: NoOpWidgetCanvasUpload()
      )
      let widgetHistoryViewModel = WidgetDrawingHistoryViewModel(
        gateway: NoOpWidgetCanvasGateway(),
        identity: WidgetSyncIdentity(
          currentUserID: DeveloperScenarioFixture.currentUserID,
          currentDisplayName: "Alex",
          partnerDisplayName: "Robin"
        )
      )

      featureDependencies = RootFeatureDependencies(
        paywallViewModel: paywallViewModel,
        paywallPresentationOverride: Self.paywallOverride(trial: PaeoniaFreeTrial(value: 14, unit: .day)) {
          await store.grantEntitlement()
          return true
        },
        pairingInviteViewModel: pairingViewModel,
        inviterFirstDayModel: DeveloperInviterFixture.firstDayModel(
          answered: false,
          canvas: widgetCanvasService,
          pendingUploads: pendingUploads
        ),
        pairingJoinViewModel: PairingJoinViewModel(
          pairingService: pairingService,
          operationProvider: operationProvider, stage: PairingInvitationSample.stage
        ),
        restoreRequestModel: RelationshipRestoreRequestModel(
          service: pairingService,
          operationProvider: operationProvider
        ),
        dailyChallengeViewModel: dailyViewModel,
        milestoneViewModel: milestoneViewModel,
        memoriesViewModel: memoriesViewModel,
        gamesViewModel: gameFlow?.games,
        visitsViewModel: homeLaunch?.visit == nil
          ? DeveloperVisitsFixture.model(seededVisits ?? VisitsLocalState(visits: visits))
          : VisitsViewModel(
            cache: arrivals.visits, pendingOperationStore: InMemoryPendingSyncOperationRepository(),
            operationProvider: operationProvider
          ),
        settingsViewModel: settingsViewModel,
        avatarStylingModel: AvatarStylingModel(gateway: DeveloperAvatarDecorationGateway(store: store)),
        // The camera sends to the chat through the stories' outbox, so it has to be the chat's own.
        storiesViewModel: avatar?.viewModel ?? gameFlow.map { _ in
          StoriesViewModel(
            cache: DeveloperAvatarStoriesCache(StoriesSnapshot()), gateway: DeveloperAvatarStoriesGateway(),
            pendingOperationStore: pendingOperationStore, operationProvider: operationProvider)
        },
        mailViewModel: DeveloperMailFixture.viewModel(mail, cache: homeLaunch?.mail == nil ? nil : arrivals.mail),
        recapViewModel: seed == .paired ? DeveloperRecapFixture.model(recaps: [DeveloperRecapFixture.localFlow]) : nil,
        homeMapTiles: mapTiles.makeStatus(),
        partnerStatusModel: DeveloperPartnerStatusFixture.model(
          partnerStatus, delay: homeLaunch?.partnerStatus ?? .zero),
        settingsPrivacyService: nil,
        settingsPrivacyOperationProvider: operationProvider,
        widgetDrawingViewModel: widgetDrawingViewModel,
        widgetHistoryViewModel: widgetHistoryViewModel,
        widgetHistoryThumbnailLoader: NoOpWidgetRevisionThumbnailLoader(),
        partnerPresenceModel: presence ?? PartnerPresenceModel(gateway: UnavailablePartnerPresenceGateway()),
        topicsViewModel: topics, waitingLetterModel: waitingLetter.model(pairing: pairingService)
      )
    }

    static func paywallOverride(
      trial: PaeoniaFreeTrial?, onPurchase: @escaping @MainActor () async -> Bool
    ) -> PaywallPresentationOverride {
      PaywallPresentationOverride(
        presentation: { billingPeriod in
          PaywallPresentation(
            billingPeriod: billingPeriod,
            product: nil,
            freeTrial: trial,
            isPurchasing: false,
            isLoading: false,
            price: PaywallPrice(
              amount: billingPeriod == .monthly ? 39 : 249,
              format: .currency(code: "NOK")
            )
          )
        },
        purchaseIsEnabled: true,
        onPurchase: onPurchase
      )
    }
  }

  extension DeveloperLocalFlowEnvironment {
    /// An answer to today's question, or to yesterday's, lands while Us is on screen.
    func landLaterAnswer() async {
      if let delay = homeLaunch?.yesterdaysAnswer {
        try? await Task.sleep(for: delay)
        guard !Task.isCancelled else { return }
        _ = try? await dailyService.partnerAnsweredYesterday(currentUserID: DeveloperScenarioFixture.currentUserID)
        await dailyViewModel.reload()
        return
      }
      guard let later = exchangeFlow?.todayLater else { return }
      try? await Task.sleep(for: .seconds(8))
      guard !Task.isCancelled else { return }
      await dailyService.change(today: later)
      await dailyViewModel.reload()
    }

    func happen(_ news: DeveloperPartnerNews) async {
      await news.happen(daily: dailyService, viewModel: dailyViewModel, stories: storiesCache)
    }

    func partnerJoins() async {
      try? await visibilityStore.save(DeveloperPartnerJoin.nobodySharesLocation)
      await store.partnerJoined()
      await rootViewModel.refreshAfterPairingChange()
    }

    func prepareHomeLaunch() async {
      guard let homeLaunch else { return }
      async let map: Void = seedMap(homeLaunch)
      async let drawing: Void = fetchPartnerDrawing(after: homeLaunch.drawing)
      async let mailAndVisit: Void = arrivals.deliver(homeLaunch)
      _ = await (map, drawing, mailAndVisit)
    }

    private func seedMap(_ homeLaunch: DeveloperHomeLaunchTiming) async {
      do {
        try await Task.sleep(for: homeLaunch.location)
        if let later = homeLaunch.partnerLocationLater {
          try await homeLaunch.seedMap(
            visibility: visibilityStore, ownLocation: ownLocationStore, partnerLocated: false
          )
          try await Task.sleep(for: later)
        }
        try await homeLaunch.seedMap(visibility: visibilityStore, ownLocation: ownLocationStore)
      } catch { }
    }

    private func fetchPartnerDrawing(after delay: Duration?) async {
      guard let delay, let homeDrawing else { return }
      do {
        try await Task.sleep(for: delay)
        await homeDrawing.syncAfterRestore()
      } catch { }
    }
  }

#endif
