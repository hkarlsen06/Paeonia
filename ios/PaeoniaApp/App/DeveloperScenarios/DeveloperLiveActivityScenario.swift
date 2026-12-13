#if DEBUG
  import ActivityKit
  import SwiftUI

  nonisolated extension DeveloperScenario {
    static let liveActivityGame = DeveloperScenario(
      "live-activity-game", "Games · Robin's game on the Lock Screen",
      "The hub with Robin's Mind Meld Live Activity started on this phone without a push. "
        + "Buttons start it again, move it to Draw & Guess, and end it",
      .games
    ) { _ in DeveloperLiveActivityScenarioView() }
  }

  /// `live-activity-game`: the quiet Games hub with Robin's game Live Activity started on this
  /// phone, without a push. The buttons start it again, move it to Draw & Guess, and end it,
  /// as the server's pushes do.
  struct DeveloperLiveActivityScenarioView: View {
    var body: some View {
      DeveloperPairedScenarioHost(scenario: .gamesHubQuiet)
        .safeAreaInset(edge: .top, spacing: 0) { controls }
        .task { await start(.mindMeld) }
    }

    private var controls: some View {
      HStack(spacing: PaeoniaSpacing.space8) {
        control("Start", identifier: "developer.liveActivity.start") { await start(.mindMeld) }
        control("Draw & Guess", identifier: "developer.liveActivity.switch") { await show(.drawAndGuess) }
        control("End", identifier: "developer.liveActivity.end") { await endAll() }
      }
      .padding(.horizontal, PaeoniaSpacing.space12)
      .frame(maxWidth: .infinity)
      .background(.paeoniaBackgroundPrimary)
    }

    private func control(_ title: String, identifier: String, action: @escaping () async -> Void) -> some View {
      Button { Task { await action() } } label: {
        Text(title)
          .font(.caption.weight(.semibold))
          .padding(.horizontal, PaeoniaSpacing.space8)
          .padding(.vertical, PaeoniaSpacing.space8)
          .background(.paeoniaSurfacePrimary, in: Capsule())
          .frame(minWidth: PaeoniaSpacing.compactButtonHeight, minHeight: PaeoniaSpacing.compactButtonHeight)
          .contentShape(.rect)
      }
      .buttonStyle(.paeoniaPressableRow)
      .accessibilityIdentifier(identifier)
    }

    private func start(_ game: GameLiveActivityAttributes.Game) async {
      let touring = DeveloperScenarioLaunch.destination() == .tour
      if !touring { await endAll() }
      let activity = try? Activity.request(
        attributes: GameLiveActivityAttributes(activityID: UUID().uuidString, partnerName: "Robin"),
        content: ActivityContent(state: .init(gameKind: game, phase: .playing, turn: .none), staleDate: nil),
        pushType: nil
      )
      // Leave the Lock Screen as the tour found it.
      if touring { await activity?.end(nil, dismissalPolicy: .immediate) }
    }

    private func show(_ game: GameLiveActivityAttributes.Game) async {
      for activity in Activity<GameLiveActivityAttributes>.activities {
        let state = GameLiveActivityAttributes.ContentState(gameKind: game, phase: .playing, turn: .none)
        await activity.update(ActivityContent(state: state, staleDate: nil))
      }
    }

    private func endAll() async {
      for activity in Activity<GameLiveActivityAttributes>.activities {
        await activity.end(nil, dismissalPolicy: .immediate)
      }
    }
  }
#endif
