#if DEBUG
  import SwiftUI

  nonisolated extension DeveloperScenario {
    static let settingsAppLock = DeveloperScenario(
      "settings-app-lock", "Settings · app lock",
      "The lock's switch, off. `-paeonia-scenario-lock on` starts it on and `no-passcode` has a phone without a "
        + "passcode. Turning it on or off always works here", .settings
    ) { _ in DeveloperAppLockHost() }
  }

  private struct DeveloperAppLockHost: View {
    @State private var model: AppLockModel

    init() {
      let start = UserDefaults.standard.string(forKey: "paeonia-scenario-lock")
      _model = State(initialValue: AppLockModel(
        store: Store(isEnabled: start == "on"), authenticator: Authenticator(hasPasscode: start != "no-passcode")
      ))
    }

    var body: some View {
      DeveloperSettingsScenarioView(scenario: .settings).environment(model)
    }

    /// The real one would lock this phone's widgets.
    nonisolated private struct Store: AppLockPersisting {
      var isEnabled: Bool
      var timeout = AppLockTimeout.default

      func clear() {}
    }

    private struct Authenticator: AppLockAuthenticating {
      let hasPasscode: Bool

      func capability() -> AppLockCapability { AppLockCapability(biometry: .faceID, canAuthenticate: hasPasscode) }
      func authenticate(reason _: String) -> AppLockAuthResult { .success }
    }
  }
#endif
