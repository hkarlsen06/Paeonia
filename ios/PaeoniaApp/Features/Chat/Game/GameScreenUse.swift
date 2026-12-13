import SwiftUI
import UIKit

/// Whether the person is using the screen: a finger on it, a touch a moment ago, or the keyboard
/// up. A peek that lifts the game waits until they are not, so the game does not move under
/// their finger or their typing. `GameScreenUseWatcher` keeps it up to date.
final class GameScreenUse {
    /// How long after a touch the person may still be aiming the next one.
    private static let settle: Duration = .milliseconds(600)

    fileprivate var fingerIsDown = false
    fileprivate var keyboardIsUp = false
    private var lastTouch: ContinuousClock.Instant?

    private var isInUse: Bool {
        fingerIsDown || keyboardIsUp || lastTouch.map { ContinuousClock.now - $0 < Self.settle } == true
    }

    fileprivate func touched(down: Bool) {
        fingerIsDown = down
        lastTouch = .now
    }

    /// Waits until the person stops using the screen. False when that takes longer than `limit`,
    /// or the task is cancelled.
    func becomesFree(within limit: Duration) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while isInUse {
            guard ContinuousClock.now < deadline else { return false }
            do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
        }
        return !Task.isCancelled
    }
}

/// Follows the fingers on the window this view is in, and the keyboard, for `use`.
struct GameScreenUseWatcher: View {
    let use: GameScreenUse

    var body: some View {
        PaeoniaWindowTouches(changed: use.touched, detached: { use.fingerIsDown = false })
            .allowsHitTesting(false)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                use.keyboardIsUp = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                use.keyboardIsUp = false
            }
    }
}
