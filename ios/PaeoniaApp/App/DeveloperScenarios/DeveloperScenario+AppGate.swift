#if DEBUG
  import SwiftUI

  /// The two full-screen notices the operator can switch on from the relay.
  nonisolated extension DeveloperScenario {
    static let appGate: [DeveloperScenario] = [appGateUpdate, appGateMaintenance]

    static let appGateUpdate = DeveloperScenario(
      "app-gate-update", "App gate · update", "This version is too old to open", .launchAndAuth
    ) { _ in AppGateScreen(gate: .update) }

    static let appGateMaintenance = DeveloperScenario(
      "app-gate-maintenance", "App gate · maintenance", "The operator's own text while the app is paused",
      .launchAndAuth
    ) { _ in
      AppGateScreen(
        gate: .maintenance(message: "We are moving Paeonia tonight. Everything is safe and we are back by 07:00.")
      )
    }
  }
#endif
