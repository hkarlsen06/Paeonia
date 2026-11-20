#if DEBUG
  import SwiftUI
  import UserNotifications

  /// Robin answers today's question while Home is open, and the push about it arrives while the app
  /// is open. With Robin in the app the news shows in Robin's picture, and without it as a banner.
  nonisolated extension DeveloperScenario {
    static let foregroundNotices: [DeveloperScenario] = [
      foregroundDailyAnswerPresence, foregroundDailyAnswerBanner,
      foregroundDrawingOpen, foregroundDrawingBannerThenOpen,
    ]

    static let foregroundDailyAnswerPresence = DeveloperScenario(
      "foreground-daily-answer", "Notifications · Robin answers while Us is open",
      "Robin, who is in the app, answers today's question while you look at Us", .deepLinks
    ) { _ in
      DeveloperLocalFlowHost(
        seed: .paired, avatarStories: .noStory, presence: DeveloperPresenceFixture.model(partner: PartnerPresence()),
        partnerAnswersAfter: .seconds(12))
    }

    static let foregroundDailyAnswerBanner = DeveloperScenario(
      "foreground-daily-answer-banner", "Notifications · Robin answers and leaves",
      "Robin answers today's question and leaves the app while you look at Us", .deepLinks
    ) { _ in DeveloperLocalFlowHost(seed: .paired, avatarStories: .noStory, partnerAnswersAfter: .seconds(12)) }

    static let foregroundDrawingOpen = DeveloperScenario(
      "foreground-drawing-open", "Notifications · Robin draws while the drawing is open",
      "Robin draws while you look at the drawing, so no banner shows", .deepLinks
    ) { _ in DeveloperForegroundDrawingFlow(opensDrawingFirst: true) }

    static let foregroundDrawingBannerThenOpen = DeveloperScenario(
      "foreground-drawing-banner-then-open", "Notifications · Robin draws, then you open the drawing",
      "Robin's drawing banner shows on Us and leaves when the drawing opens", .deepLinks
    ) { _ in DeveloperForegroundDrawingFlow(opensDrawingFirst: false) }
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

    static func partnerAnsweredToday(coupleDayID: UUID?) -> UNNotificationContent {
      let content = UNMutableNotificationContent()
      content.title = "Robin answered today's question"
      content.body = "Answer it to see what they said."
      content.threadIdentifier = "daily"
      content.userInfo = [
        "type": "daily_challenge_completed",
        "route": "daily",
        "actor_user_id": DeveloperScenarioFixture.partnerUserID.uuidString,
        "deeplink": "paeonia://daily/today" + (coupleDayID.map { "?coupleDayId=\($0.uuidString)" } ?? ""),
      ]
      return content
    }
  }
#endif
