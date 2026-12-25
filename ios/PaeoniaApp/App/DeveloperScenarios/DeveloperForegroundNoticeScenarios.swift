#if DEBUG
  import SwiftUI
  import UserNotifications

  /// What Robin does while the app is open, told once from the live feed or the push about it. With
  /// Robin's picture out the news shows in it, and without it as a banner.
  nonisolated extension DeveloperScenario {
    static let foregroundNotices: [DeveloperScenario] = [
      foregroundDailyAnswerPresence, foregroundDailyAnswerBanner, foregroundDailyAnswerWithoutPush,
      foregroundDailyAnswerOnGames, foregroundDailyAnswerPushedScreen, foregroundDailyAnswerTucked,
      foregroundLetter, foregroundLetterOpened, foregroundStory, foregroundGameInvite,
      foregroundDrawingOpen, foregroundDrawingBannerThenOpen,
    ]

    static let foregroundDailyAnswerPresence = DeveloperScenario(
      "foreground-daily-answer", "Notifications · Robin answers while Us is open",
      "Robin answers. The push ten seconds later stays quiet, and one about a game after it shows", .deepLinks
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, avatarStories: .noStory,
        presence: DeveloperPresenceFixture.model(partner: .at(.tab(.us)), noticeDuration: .seconds(5)),
        partnerNews: .answer(pushes: true))
    }

    static let foregroundDailyAnswerBanner = DeveloperScenario(
      "foreground-daily-answer-banner", "Notifications · Robin answers and leaves",
      "Robin answers today's question and leaves the app while you look at Us", .deepLinks
    ) { _ in DeveloperLocalFlowHost(seed: .paired, avatarStories: .noStory, partnerNews: .answer(pushes: true)) }

    static let foregroundDailyAnswerWithoutPush = DeveloperScenario(
      "foreground-daily-answer-no-push", "Notifications · Robin answers, notifications off",
      "Robin answers today's question while you look at Us, and no push arrives", .deepLinks
    ) { _ in answerWithoutPush() }

    static let foregroundDailyAnswerOnGames = DeveloperScenario(
      "foreground-daily-answer-games", "Notifications · Robin answers while Games is open",
      "Robin answers today's question while you look at Games, and no push arrives", .deepLinks
    ) { _ in answerWithoutPush(launchLink: "paeonia://games") }

    static let foregroundDailyAnswerPushedScreen = DeveloperScenario(
      "foreground-daily-answer-pushed", "Notifications · Robin answers while Topics is open",
      "Robin answers today's question while you look at the Topics shelf, and no push arrives", .deepLinks
    ) { _ in answerWithoutPush(launchLink: "paeonia://topics") }

    static let foregroundDailyAnswerTucked = DeveloperScenario(
      "foreground-daily-answer-tucked", "Notifications · Robin answers with the picture tucked away",
      "Robin answers today's question while the picture is at the edge, so a banner says it", .deepLinks
    ) { _ in answerWithoutPush(mode: .tucked(edge: .trailing, pending: nil)) }

    static let foregroundLetter = DeveloperScenario(
      "foreground-letter", "Notifications · a letter arrives, notifications off",
      "Robin's letter arrives while you look at Us, and no push arrives", .deepLinks
    ) { _ in
      withRobinHere(mail: DeveloperMailSeed(letters: [], later: DeveloperLaterLetters(delay: .seconds(12)) {
        [DeveloperMailFixture.sent(from: DeveloperScenarioFixture.partnerUserID, openedAt: nil)]
      }))
    }

    static let foregroundLetterOpened = DeveloperScenario(
      "foreground-letter-opened", "Notifications · Robin opens your letter, notifications off",
      "Robin opens a letter you sent while you look at Us, and no push arrives", .deepLinks
    ) { _ in
      let me = DeveloperScenarioFixture.currentUserID
      return withRobinHere(mail: DeveloperMailSeed(
        letters: [DeveloperMailFixture.sent(from: me, openedAt: nil)],
        later: DeveloperLaterLetters(delay: .seconds(12)) { [DeveloperMailFixture.sent(from: me, openedAt: .now)] }))
    }

    static let foregroundStory = DeveloperScenario(
      "foreground-story", "Notifications · Robin shares a story, notifications off",
      "Robin shares a story while you look at Games, and no push arrives", .deepLinks
    ) { _ in withRobinHere(launchLink: "paeonia://games", news: .story) }

    static let foregroundGameInvite = DeveloperScenario(
      "foreground-game-invite", "Notifications · Robin wants to play",
      "Robin asks you to play Four in a Row while you look at Us", .deepLinks
    ) { _ in withRobinHere(news: .gameInvite) }

    @MainActor private static func answerWithoutPush(
      launchLink: String? = nil, mode: PresencePillMode = .avatar(notice: nil)
    ) -> some View {
      withRobinHere(launchLink: launchLink, mode: mode, news: .answer(pushes: false))
    }

    @MainActor private static func withRobinHere(
      launchLink: String? = nil, mode: PresencePillMode = .avatar(notice: nil),
      mail: DeveloperMailSeed = .none, news: DeveloperPartnerNews? = nil
    ) -> some View {
      DeveloperLocalFlowHost(
        seed: .paired, gameConversation: .connectFourPartnerTurn, launchLink: launchLink, avatarStories: .noStory,
        mail: mail,
        presence: DeveloperPresenceFixture.model(
          partner: .at(.tab(.us)), mode: mode, noticeDuration: .seconds(5)),
        partnerNews: news)
    }

    static let foregroundDrawingOpen = DeveloperScenario(
      "foreground-drawing-open", "Notifications · Robin draws while the drawing is open",
      "Robin draws while you look at the drawing, so no banner shows", .deepLinks
    ) { _ in DeveloperForegroundDrawingFlow(opensDrawingFirst: true) }

    static let foregroundDrawingBannerThenOpen = DeveloperScenario(
      "foreground-drawing-banner-then-open", "Notifications · Robin draws, then you open the drawing",
      "Robin's drawing banner shows on Us and leaves when the drawing opens", .deepLinks
    ) { _ in DeveloperForegroundDrawingFlow(opensDrawingFirst: false) }
  }

  /// What the partner does twelve seconds after the app is paired. It reaches the app as the live feed
  /// brings it. An answer's push arrives ten seconds later, when the server sends it, and a push about
  /// a game after that, which shows that pushes do reach the app.
  nonisolated enum DeveloperPartnerNews: Sendable {
    /// Without `pushes` no push reaches the app, as when notifications are off.
    case answer(pushes: Bool)
    case story
    case gameInvite

    @MainActor
    func happen(
      daily: DeveloperDailyChallengeService, viewModel: DailyChallengeViewModel, stories: DeveloperAvatarStoriesCache?
    ) async {
      let owner = DeveloperScenarioFixture.currentUserID
      do {
        try await Task.sleep(for: .seconds(12))
        switch self {
        case let .answer(pushes):
          let result = try await daily.partnerAnswersToday(currentUserID: owner)
          viewModel.apply(result)
          guard pushes else { return }
          try await Task.sleep(for: .seconds(10))
          PaeoniaAppDelegate.presentInForeground(
            DeveloperForegroundPush.partnerAnsweredToday(result.snapshot.todayQuestion))
          try await Task.sleep(for: .seconds(3))
          PaeoniaAppDelegate.presentInForeground(DeveloperForegroundPush.partnerWantsToPlay)
        case .story:
          let story = Story(
            id: UUID(), authorUserID: DeveloperScenarioFixture.partnerUserID,
            mediaAssetID: DeveloperMailFixture.photo, caption: nil, createdAt: .now, mediaType: .image)
          guard let stories else { return }
          let generation = await stories.purgeGeneration
          _ = await stories.update(ownerUserID: owner, ifGeneration: generation) { $0.stories.append(story) }
          LocalStoreChanges.post(.stories, ownerUserID: owner)
        case .gameInvite:
          PaeoniaAppDelegate.presentInForeground(DeveloperForegroundPush.partnerWantsToPlay)
        }
      } catch { }
    }
  }

  struct DeveloperLaterLetters {
    let delay: Duration
    let letters: () -> [Letter]
  }

  extension DeveloperMailFixture {
    /// Saves the letters and posts a store change, as the live feed does.
    static func deliver(_ later: DeveloperLaterLetters, to cache: DeveloperMailCache) async {
      guard (try? await Task.sleep(for: later.delay)) != nil else { return }
      let owner = DeveloperScenarioFixture.currentUserID
      await cache.save(snapshot(of: later.letters()), ownerUserID: owner)
      LocalStoreChanges.post(.mail, ownerUserID: owner)
    }

    /// One letter that arrived just now, from `author` to the other partner.
    static func sent(from author: UUID, openedAt: Date?) -> Letter {
      let me = DeveloperScenarioFixture.currentUserID
      return Letter(
        id: waitingLetterID, authorUserID: author,
        recipientUserID: author == me ? DeveloperScenarioFixture.partnerUserID : me, templateKey: .goodMorning,
        body: "Good morning, love.", mediaAssetID: nil, deliveryKind: nil, deliverAt: nil,
        state: openedAt == nil ? .delivered : .opened, deliveredAt: .now, openedAt: openedAt, createdAt: .now)
    }
  }

  /// Robin draws while the app is open, and the push about it arrives. With `opensDrawingFirst` the
  /// drawing is already open. Without it the push arrives on Us and the drawing opens after it.
  @MainActor
  private struct DeveloperForegroundDrawingFlow: View {
    let opensDrawingFirst: Bool

    var body: some View {
      DeveloperLocalFlowHost(
        seed: .paired, launchLink: opensDrawingFirst ? PaeoniaWidgetDeepLink.drawingURL.absoluteString : nil,
        avatarStories: .noStory)
        .task {
          try? await Task.sleep(for: .seconds(3))
          guard !Task.isCancelled else { return }
          PaeoniaAppDelegate.presentInForeground(DeveloperForegroundPush.partnerDrew)
          guard !opensDrawingFirst else { return }
          try? await Task.sleep(for: .seconds(2))
          guard !Task.isCancelled else { return }
          PaeoniaNotificationRouter.shared.route(.widgetDrawing)
        }
    }
  }

  /// Pushes as the server sends them, for scenarios that show what the open app does with one.
  nonisolated enum DeveloperForegroundPush {
    static var partnerDrew: UNNotificationContent {
      let content = UNMutableNotificationContent()
      content.title = "Robin"
      content.body = "Drew something for you"
      content.threadIdentifier = "widget"
      content.userInfo = [
        "type": "widget_updated",
        "route": "widget",
        "actor_user_id": DeveloperScenarioFixture.partnerUserID.uuidString,
      ]
      return content
    }

    static var partnerWantsToPlay: UNNotificationContent {
      let content = UNMutableNotificationContent()
      content.title = "Your partner wants to play Four in a Row with you"
      content.body = "Join in when you're ready."
      content.userInfo = [
        "type": "game_invite",
        "actor_user_id": DeveloperScenarioFixture.partnerUserID.uuidString,
        "deeplink": "paeonia://games/connect-four",
      ]
      return content
    }

    static func partnerAnsweredToday(_ question: DailyChallengeQuestion?) -> UNNotificationContent {
      let content = UNMutableNotificationContent()
      content.title = "Robin answered today's question"
      content.body = "Answer it to see what they said."
      content.threadIdentifier = "daily"
      content.userInfo = [
        "type": "daily_challenge_completed",
        "route": "daily",
        "actor_user_id": DeveloperScenarioFixture.partnerUserID.uuidString,
        "deeplink": "paeonia://daily/today" + (question.map { "?coupleDayId=\($0.coupleDayID.uuidString)" } ?? ""),
        "instance_ids": question.map { [$0.id.uuidString.lowercased()] } ?? [],
      ]
      return content
    }
  }
#endif
