import Foundation
@testable import PaeoniaApp

/// An App Lock with its own store, clock and Face ID. It starts locked when enabled, as a cold launch does.
@MainActor
struct AppLockTestFixture {
    nonisolated final class FakeStore: AppLockPersisting {
        var isEnabled = false
        var timeout: AppLockTimeout = .default
        func clear() {
            isEnabled = false
            timeout = .default
        }
    }

    final class FakeAuthenticator: AppLockAuthenticating {
        var canAuthenticate = true
        var result: AppLockAuthResult = .cancelled
        func capability() -> AppLockCapability {
            AppLockCapability(biometry: .faceID, canAuthenticate: canAuthenticate)
        }
        // swiftlint:disable:next async_without_await
        func authenticate(reason: String) async -> AppLockAuthResult { result }
    }

    final class FakeClock {
        var instant = ContinuousClock.now
    }

    let store = FakeStore()
    let authenticator = FakeAuthenticator()
    let clock = FakeClock()
    let model: AppLockModel

    init(enabled: Bool, timeout: AppLockTimeout = .afterOneMinute) {
        store.isEnabled = enabled
        store.timeout = timeout
        let clock = clock
        model = AppLockModel(store: store, authenticator: authenticator, now: { clock.instant })
    }

    /// A trip to the background of `seconds`, ending with the app in front.
    func leaveAndReturn(afterSeconds seconds: Int) {
        model.sceneWillResignActive()
        model.sceneDidEnterBackground()
        clock.instant += .seconds(seconds)
        model.sceneDidBecomeActive()
    }
}
