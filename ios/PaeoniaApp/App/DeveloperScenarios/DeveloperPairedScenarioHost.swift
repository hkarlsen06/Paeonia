#if DEBUG
  import Foundation
  import SwiftUI

  @MainActor
  struct DeveloperPairedScenarioHost: View {
    @State private var selection: MainTab
    @State private var deepLink: PaeoniaDeepLink?
    @State private var dailyChallengeViewModel: DailyChallengeViewModel
    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    /// Counts how often the standalone answer flow was closed, so it opens again.
    @State private var answerFlowOpenings = 0
    @State private var milestoneViewModel: RelationshipMilestoneViewModel
    @State private var memoriesViewModel: MemoriesViewModel
    @State private var gamesViewModel: GamesViewModel
    @State private var visitsViewModel: VisitsViewModel
    /// Us reads the notification settings for its card about the partner's name.
    @State private var settingsViewModel: SettingsViewModel
    /// How far Robin has got on the selected route.
    @State private var partnerStop = 0
    /// Where `home-map-share-location` has got.
    @State private var shareLocationState = CoupleMapState.currentUnknown
    /// The games cache, where `home-partner-leaves-game` takes Robin out of the game.
    private let gamesCache: any GamesCaching
    private let locationViewModel: LocationMapViewModel
    private let mapTiles: HomeMapTileStatus?
    /// The drawing on the Home tile in the scenarios about a reaction to it.
    @State private var homeDrawing: DeveloperHomeDrawing?
    @State private var reactionStore: ReactionStore
    private let scenario: DeveloperScenario

    init(scenario: DeveloperScenario) {
      self.scenario = scenario
      let operationProvider = DeveloperScenarioOperationProvider()
      _selection = State(initialValue: Self.initialTab(for: scenario))
      _deepLink = State(
        initialValue: Self.opensAnswerFlow(scenario)
          ? .dailyToday(coupleDayID: DeveloperScenarioDailyFixture.coupleDayID)
          : scenario == .recapLeapDay ? .dates : nil
      )

      _dailyChallengeViewModel = State(
        initialValue: Self.makeDailyChallengeViewModel(scenario: scenario, operationProvider: operationProvider)
      )
      _milestoneViewModel = State(
        initialValue: RelationshipMilestoneViewModel(
          dataService: RelationshipStartedOnDataService(
            accessSnapshotStore: InMemoryAccessSyncSnapshotRepository(),
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
          ),
          operationProvider: operationProvider
        )
      )
      let memories = Self.memoryRecords(for: scenario)
      _memoriesViewModel = State(
        initialValue: Self.makeMemoriesViewModel(records: memories, operationProvider: operationProvider)
      )
      let drawing = DeveloperReactionFixture.homeDrawing(for: scenario)
      _homeDrawing = State(initialValue: drawing)
      _reactionStore = State(
        initialValue: DeveloperReactionFixture.store(for: scenario, drawing: drawing, memories: memories)
      )
      let gamesDependencies = DeveloperGamesScenarioFactory.dependencies(for: scenario)
      gamesCache = gamesDependencies.cache
      _gamesViewModel = State(initialValue: GamesViewModel(dependencies: gamesDependencies))
      _visitsViewModel = State(initialValue: DeveloperVisitsFixture.model(for: scenario))
      _settingsViewModel = State(initialValue: .pairedScenario(offersPartnerName: scenario == .homePartnerName))
      locationViewModel = Self.makeLocationViewModel(operationProvider: operationProvider)
      mapTiles = scenario == .homeMapShareLocationOutage ? DeveloperHomeMapTiles.outage.makeStatus() : nil
    }

    private var sharesLocationLater: Bool {
      scenario == .homeMapShareLocation || scenario == .homeMapShareLocationOutage
    }

    private static let partnerCapturedAt = Date.now.addingTimeInterval(-7_200)
    /// Paired home shows the longest status the Us header gets, "Sammen · Akkurat nå".
    private static let partnerCapturedJustNow = Date.now

    private var readyMapState: CoupleMapState {
      .ready(
        current: LocationPoint(latitude: 59.9139, longitude: 10.7522, capturedAt: .now.addingTimeInterval(-60)),
        partner: partnerLocation,
        partnerWasStaleAtLastRefresh: false
      )
    }

    private var partnerLocation: LocationPoint {
      let stop: (latitude: Double, longitude: Double) = switch scenario {
      case .homeMapApart, .homeMapShareLocation, .homeMapShareLocationOutage: Self.partnerStops[0]
      default: route?[partnerStop] ?? Self.partnerStops[3]
      }
      let capturedAt = scenario == .pairedHome ? Self.partnerCapturedJustNow : Self.partnerCapturedAt
      return LocationPoint(latitude: stop.latitude, longitude: stop.longitude, capturedAt: capturedAt)
    }

    /// A store of its own, emptied once per launch, so today's question opens by itself on every run.
    private static let todaysQuestionOpenings: TodaysQuestionOpeningStore = {
      let suiteName = "no.paeonia.scenario.todaysQuestionOpenings"
      let defaults = UserDefaults(suiteName: suiteName) ?? .standard
      defaults.removePersistentDomain(forName: suiteName)
      return TodaysQuestionOpeningStore(defaults: defaults)
    }()

    /// Scenarios that show the answer flow on its own, for today's question.
    private static func opensAnswerFlow(_ scenario: DeveloperScenario) -> Bool {
      scenario == .questionAnswerFlow || scenario == .questionAnswerFlowLoading
        || scenario == .questionPartnerAnswersMeanwhile
        || scenario == .questionPartnerWriting || scenario == .questionPartnerSkips
    }

    private static func makeDailyChallengeViewModel(
      scenario: DeveloperScenario,
      operationProvider: DeveloperScenarioOperationProvider
    ) -> DailyChallengeViewModel {
      let pendingOperationStore: any PendingSyncOperationPersisting =
        scenario == .questionsOfflineQueued
        ? DeveloperOfflineDailyOperationStore()
        : InMemoryPendingSyncOperationRepository()
      let service = DeveloperDailyChallengeService(
        mode: .mode(for: scenario), pendingOperationStore: pendingOperationStore,
        initialLoadDelay: scenario == .questionAnswerFlowLoading ? .seconds(3) : .zero
      )
      return DailyChallengeViewModel(
        service: service,
        operationProvider: operationProvider,
        draftStore: DeveloperScenarioDailyDraftStore(),
        mediaDraftStore: DeveloperScenarioMediaDraftStore(),
        pendingOperationStore: pendingOperationStore,
        snapshotCache: DeveloperScenarioSnapshotCache(),
        now: { DeveloperScenarioFixture.now }
      )
    }

    private static func makeMemoriesViewModel(
      records: [MemoryRecord],
      operationProvider: DeveloperScenarioOperationProvider
    ) -> MemoriesViewModel {
      MemoriesViewModel(
        memoryService: DeveloperScenarioMemoryDataService(records: records),
        operationProvider: operationProvider,
        attachesMedia: false,
        mediaImageCache: nil
      )
    }

    /// The Home map's other states, by name, for screenshots.
    private static var protoMapState: CoupleMapState? {
      switch UserDefaults.standard.string(forKey: "proto.home.mapState") {
      case "loading": .loading
      case "currentUnknown": .currentUnknown
      case "startingToShare": .startingToShare
      case "locatingCurrent": .locatingCurrent
      case "currentLocationMissing": .currentLocationMissing
      case "sharingPaused": .sharingPaused(until: .now.addingTimeInterval(3 * 3_600))
      case "locationAccessOff": .locationAccessOff
      case "waitingForPartnerLocation": .waitingForPartnerLocation
      case "partnerNotSharing": .partnerUnknown(.notSharing)
      case "relationshipEnded": .partnerUnknown(.relationshipEnded)
      case "unavailable": .partnerUnknown(.unknown("prototype"))
      default: nil
      }
    }

    private static func makeLocationViewModel(
      operationProvider: DeveloperScenarioOperationProvider
    ) -> LocationMapViewModel {
      LocationMapViewModel(
        visibilityStore: InMemoryLocationVisibilityRepository(),
        ownLocationStore: InMemoryOwnLocationSnapshotRepository(),
        pendingOperationStore: InMemoryPendingSyncOperationRepository(),
        operationProvider: operationProvider,
        locationCapture: DeveloperScenarioLocationCapture()
      )
    }

    @ViewBuilder
    var body: some View {
      // A widget or a Live Activity opens its link in the scenario, as it does in the app.
      content.onOpenURL { url in
        if let link = PaeoniaDeepLink(url) { deepLink = link }
      }
    }

    @ViewBuilder
    private var content: some View {
      if Self.opensAnswerFlow(scenario) {
        // Nothing sits behind the flow here, so closing it opens it again, as tapping
        // the answered card does. An answered question then opens its conversation.
        // The setup below runs once, not on each opening.
        Group {
          DailyChallengeAnswerFlow(viewModel: dailyChallengeViewModel, onClose: { answerFlowOpenings += 1 })
            .id(answerFlowOpenings)
        }
          .paeoniaBanner(bannerCenter)
          .task {
            await dailyChallengeViewModel.configure(
              participants: DailyChallengeParticipants(
                currentUserID: DeveloperScenarioFixture.currentUserID,
                currentDisplayName: "Alex",
                partnerUserID: DeveloperScenarioFixture.partnerUserID,
                partnerDisplayName: "Robin"
              )
            )
            if UserDefaults.standard.bool(forKey: "paeonia-answer-seeded"),
              let question = dailyChallengeViewModel.snapshot.todayQuestion,
              question.answerKinds.contains(.photo)
            {
              await dailyChallengeViewModel.stagePhoto(
                DeveloperGuessMySpotScenarioFactory.photoData(.lake), for: question.id
              )
            }
            if scenario == .questionPartnerSkips,
              let service = dailyChallengeViewModel.service as? DeveloperDailyChallengeService
            {
              try? await Task.sleep(for: .seconds(2))
              let userID = DeveloperScenarioFixture.currentUserID
              if let result = try? await service.partnerSkipsToday(currentUserID: userID) {
                dailyChallengeViewModel.apply(result)
              }
            }
          }
      } else {
        MainTabView(
          tabs: Self.tabs(for: scenario),
          identity: MainTabIdentity(
            currentUserID: DeveloperScenarioFixture.currentUserID,
            currentDisplayName: "Alex",
            partnerUserID: DeveloperScenarioFixture.partnerUserID,
            partnerName: PartnerName(accountName: "Robin", nickname: nil),
            coupleID: DeveloperScenarioFixture.coupleID,
            relationshipStartedOn: DeveloperRecapFixture.startedOn(for: scenario) ?? "2025-09-14",
            accessNotice: scenario.accessNotice
          ),
          // A live map for the Home map layout, or the state named by
          // `-proto.home.mapState`.
          locationMapState: sharesLocationLater
            ? shareLocationState : Self.protoMapState ?? readyMapState,
          locationViewModel: locationViewModel,
          selection: $selection,
          widgetDrawingPresented: .constant(false),
          deepLink: $deepLink,
          dependencies: RootFeatureDependencies(
            dailyChallengeViewModel: dailyChallengeViewModel,
            milestoneViewModel: milestoneViewModel,
            memoriesViewModel: memoriesViewModel,
            gamesViewModel: gamesViewModel,
            visitsViewModel: visitsViewModel, settingsViewModel: settingsViewModel,
            recapViewModel: DeveloperRecapFixture.model(for: scenario),
            homeMapTiles: mapTiles, partnerStatusModel: DeveloperPartnerStatusFixture.model(for: scenario),
            partnerPresenceModel: PartnerPresenceModel(gateway: UnavailablePartnerPresenceGateway()),
            reactionStore: reactionStore
          ),
          // Past the first day with a saved card, for the `home-first-steps` scenarios.
          pairingCelebrationStore: DeveloperLocalFlowCelebrationStore(firstSteps: scenario.firstStepsProgress),
          todaysQuestionOpenings: scenario == .pairedHomeTodayOpens ? Self.todaysQuestionOpenings : nil,
          opensUnderLaunchScreen: scenario == .pairedHomeTodayOpens
        )
        .environment(\.homeWidgetPreviewLoader, homeDrawing?.loader ?? HomeWidgetPreviewLoader())
        .task { await prepareTabs() }
        .task {
          if sharesLocationLater {
            try? await Task.sleep(for: .seconds(6))
            shareLocationState = .startingToShare
            try? await Task.sleep(for: .seconds(0.5))
            shareLocationState = readyMapState
            return
          }
          guard route != nil || scenario == .homePartnerLeavesGame else { return }
          // After the launch intro has landed.
          try? await Task.sleep(for: .seconds(10))
          if scenario == .homePartnerLeavesGame {
            await partnerLeavesGame()
            return
          }
          guard let route else { return }
          for stop in route.indices.dropFirst() {
            guard !Task.isCancelled else { return }
            partnerStop = stop
            try? await Task.sleep(for: .seconds(3.5))
          }
        }
      }
    }
  }

  extension DeveloperPairedScenarioHost {
    /// Tromsø, Trondheim, Lillehammer, Oslo (together) and Bergen.
    private static let partnerStops: [(latitude: Double, longitude: Double)] = [
      (69.6492, 18.9553), (63.4305, 10.3951), (61.1153, 10.4662), (59.9142, 10.7530), (60.3913, 5.3221),
    ]
    /// Cross Alex's longitude twice, stop on it, then step east. Back in
    /// Oslo, walk between 2,372 and 2,333 metres away before coming closer.
    private static let smallSteps: [(latitude: Double, longitude: Double)] = [
      (60.4000, 10.7519), (60.4000, 10.7525), (60.4000, 10.7516), (60.4000, 10.7522), (60.4000, 10.7528),
      (59.9139, 10.7098), (59.9139, 10.7105), (59.9139, 10.7098), (59.9139, 10.7120),
    ]

    private var route: [(latitude: Double, longitude: Double)]? {
      switch scenario {
      case .homeMapPartnerMoves: Self.partnerStops
      case .homeMapSmallMoves: Self.smallSteps
      default: nil
      }
    }

    /// Robin's unread question chats in `home-unread-chats`, once the daily model has read its
    /// own empty chat cache.
    private func seedUnreadChats() async {
      guard scenario == .homeUnreadChats else { return }
      try? await Task.sleep(for: .seconds(4))
      dailyChallengeViewModel.applyThreadSummaries(Self.unreadQuestionChats)
    }

    /// Two question chats where Robin wrote last, for `home-unread-chats`.
    private static var unreadQuestionChats: [ThreadChatSummary] {
      let questions: [(UUID, String)] = [
        (DeveloperScenarioDailyFixture.questionID, "Haha the dog again 😂 he really wanted that sandwich"),
        (UUID(), "Okay but you HAVE to tell me the rest of that story tonight"),
      ]
      return questions.enumerated().map { index, question in
        let at = Date.now.addingTimeInterval(TimeInterval(-600 * (index + 1)))
        return ThreadChatSummary(
          threadID: UUID(), coupleID: DeveloperScenarioFixture.coupleID, subject: .question(question.0),
          createdAt: at, updatedAt: at, lastMessageID: UUID(), lastMessageAt: at,
          lastMessageSenderUserID: DeveloperScenarioFixture.partnerUserID, lastMessageBody: question.1
        )
      }
    }

    private func partnerLeavesGame() async {
      let owner = DeveloperGamesFixture.me
      guard let overview = await gamesCache.document(ownerUserID: owner).overview else { return }
      await gamesCache.saveOverview(overview.clearingPresence(), ownerUserID: owner)
      await gamesViewModel.reload()
    }
  }

  @MainActor
  private final class DeveloperScenarioDailyDraftStore: DailyChallengeDraftStoring {
    private var storage: [UUID: [UUID: DailyAnswerDraft]] = [:]

    func drafts(for userID: UUID) -> [UUID: DailyAnswerDraft] {
      storage[userID] ?? [:]
    }

    func setDraft(_ draft: DailyAnswerDraft, for instanceID: UUID, userID: UUID) {
      storage[userID, default: [:]][instanceID] = draft.hasContent ? draft : nil
    }

    func clearDraft(for instanceID: UUID, userID: UUID) {
      storage[userID]?[instanceID] = nil
    }
  }

  private final class DeveloperScenarioMediaDraftStore:
    DailyAnswerMediaDraftStoring,
    @unchecked Sendable
  {
    private let lock = NSLock()
    private var storage: [UUID: Data] = [:]

    func writeStagedMedia(_ data: Data, instanceID: UUID) throws {
      lock.withLock { storage[instanceID] = data }
    }

    func stagedMediaData(instanceID: UUID) -> Data? {
      lock.withLock { storage[instanceID] }
    }

    func removeStagedMedia(instanceID: UUID) {
      lock.withLock { storage[instanceID] = nil }
    }

    func clearAll() {
      lock.withLock { storage.removeAll() }
    }
  }

  extension DeveloperPairedScenarioHost {
    /// The root loads the location model in the app. Here only the You tab reads it before the map does.
    fileprivate func prepareTabs() async {
      await seedUnreadChats()
      await homeDrawing?.showWithReactions()
      guard scenario == .youTab else { return }
      await locationViewModel.configure(
        identity: LocationIdentity(
          currentUserID: DeveloperScenarioFixture.currentUserID, coupleID: DeveloperScenarioFixture.coupleID
        )
      )
    }

    fileprivate static func memoryRecords(for scenario: DeveloperScenario) -> [MemoryRecord] {
      switch scenario {
      case .memoriesPopulated:
        return DeveloperScenarioFixture.memoryRecords()
      case .memoriesCards:
        return DeveloperMemoryCardFixture.records()
      case .memoriesMapTab:
        DeveloperMemoriesMapFixture.seedPhotos()
        return DeveloperMemoriesMapFixture.records(withPlaces: true)
      case .visitEndedPartnerAdded:
        return [DeveloperVisitsFixture.partnerVisitMemory()]
      default:
        return []
      }
    }

    /// The You tab is left out unless the scenario is about it.
    fileprivate static func tabs(for scenario: DeveloperScenario) -> [MainTab] {
      scenario == .youTab ? MainTab.allCases : [.us, .questions, .games, .memories]
    }

    fileprivate static func initialTab(for scenario: DeveloperScenario) -> MainTab {
      switch scenario {
      case .questions, .questionsPartial, .questionsRevealed, .questionsEmpty,
        .questionsLoading, .questionsError, .questionsHistory, .questionAnswerFlow, .questionAnswerFlowLoading,
        .questionPartnerAnswersMeanwhile, .questionPartnerWriting, .questionPartnerSkips:
        .questions
      case .memoriesEmpty, .memoriesPopulated, .memoriesCards, .memoriesMapTab:
        .memories
      case .gamesSetup, .gamesPartnerPicked, .gamesHubYourTurn, .gamesHubWaiting, .gamesHubReveal,
        .gamesHubPartnerHere, .exquisiteCorpseHubYourTurn, .exquisiteCorpseHubPartnerDrawing,
        .exquisiteCorpseHubReveal, .exquisiteCorpseHubNotStarted, .gamesHubBoardGames, .gamesHubQuiet:
        .games
      case .youTab:
        .settings
      default:
        .us
      }
    }
  }

  private struct DeveloperScenarioSnapshotCache: DailyChallengeSnapshotCaching {
    func load(ownerUserID _: UUID) -> DailyChallengeRemoteSnapshotRow? { nil }
    func save(_: DailyChallengeRemoteSnapshotRow, ownerUserID _: UUID) {}
    func clearAll() {}
  }

  @MainActor
  private final class DeveloperScenarioLocationCapture: ForegroundLocationCapturing {
    // swiftlint:disable:next async_without_await
    func captureCurrentLocation() async throws -> LocationPoint {
      throw ForegroundLocationCaptureError.unavailable
    }
  }
#endif
