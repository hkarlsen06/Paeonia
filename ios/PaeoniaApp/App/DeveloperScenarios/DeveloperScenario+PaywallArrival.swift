#if DEBUG
  import SwiftUI

  nonisolated extension DeveloperScenario {
    static let paywallArrival: [DeveloperScenario] = [
      paywallArrivalPlays,
      paywallArrivalStill("paywall-arrival-still-drift", .drift),
      paywallArrivalStill("paywall-arrival-still-gather", .gather),
      paywallArrivalStill("paywall-arrival-still-bloom", .bloom),
      paywallArrivalStill("paywall-arrival-still-breath", .breath),
      paywallArrivalStill("paywall-arrival-still-fold", .fold),
      paywallArrivalStill("paywall-arrival-still-hand-off", .handOff),
    ]

    static let paywallArrivalPlays = DeveloperScenario(
      "paywall-arrival", "Paywall · arrival",
      "Setup finishes a second in, then a peony opens and folds into the mark. Touch to skip", .paywall
    ) { _ in DeveloperPaywallArrivalScenarioView(still: nil) }

    private static func paywallArrivalStill(_ id: String, _ beat: PaywallArrivalBeat) -> DeveloperScenario {
      let name = id.replacing("paywall-arrival-still-", with: "").replacing("-", with: " ")
      return DeveloperScenario(
        id, "Paywall · arrival, \(name)",
        "The arrival stopped \(beat.stillTime) s after setup finished", .paywall
      ) { _ in DeveloperPaywallArrivalScenarioView(still: beat) }
    }
  }

  struct DeveloperPaywallArrivalScenarioView: View {
    let still: PaywallArrivalBeat?

    @State private var player: PaywallArrivalPlayer
    @State private var hasFinishedSetup = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.scenePhase) private var scenePhase

    init(still: PaywallArrivalBeat?) {
      self.still = still
      let player = PaywallArrivalPlayer()
      if let still {
        player.showStill(at: still.stillTime)
      } else {
        player.observe(PaywallArrivalInput(route: .setup, allowsMotion: true, isInBackground: false))
      }
      _player = State(initialValue: player)
    }

    var body: some View {
      DeveloperPaywallScenarioView(scenario: .paywallDrawing, arrival: player)
        .task {
          guard still == nil else { return }
          try? await Task.sleep(for: .seconds(1))
          hasFinishedSetup = true
        }
        .onChange(of: input, initial: true) { _, input in
          if still == nil {
            player.observe(input)
          }
        }
    }

    private var input: PaywallArrivalInput {
      PaywallArrivalInput(
        route: hasFinishedSetup ? .paywall : .setup,
        allowsMotion: !reduceMotion && !voiceOverEnabled,
        isInBackground: scenePhase == .background
      )
    }
  }
#endif
