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
        FingerWatch(use: use)
            .allowsHitTesting(false)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                use.keyboardIsUp = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidHideNotification)) { _ in
                use.keyboardIsUp = false
            }
    }
}

private struct FingerWatch: UIViewRepresentable {
    let use: GameScreenUse

    func makeUIView(context _: Context) -> FingerWatchView {
        FingerWatchView(recognizer: FingerRecognizer(use: use))
    }

    func updateUIView(_: FingerWatchView, context _: Context) {}
}

/// Puts the recognizer on the window, so it sees every finger whatever it lands on.
private final class FingerWatchView: UIView {
    private let recognizer: FingerRecognizer

    init(recognizer: FingerRecognizer) {
        self.recognizer = recognizer
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        recognizer.view?.removeGestureRecognizer(recognizer)
        if let window {
            window.addGestureRecognizer(recognizer)
        } else {
            recognizer.forgetFingers()
        }
    }
}

/// Notes when fingers come down and when the last one lifts, without taking part in what they do.
private final class FingerRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    private let use: GameScreenUse

    init(use: GameScreenUse) {
        self.use = use
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_: Set<UITouch>, with _: UIEvent) {
        use.touched(down: true)
    }

    override func touchesEnded(_: Set<UITouch>, with event: UIEvent) {
        failOnceLifted(event)
    }

    override func touchesCancelled(_: Set<UITouch>, with event: UIEvent) {
        failOnceLifted(event)
    }

    /// Never recognizes, so it never takes a touch from anything else. UIKit resets it once every
    /// finger is up, also after another gesture has won.
    private func failOnceLifted(_ event: UIEvent) {
        let lifted = event.allTouches?.allSatisfy { $0.phase == .ended || $0.phase == .cancelled } ?? true
        if lifted { state = .failed }
    }

    override func reset() {
        super.reset()
        use.touched(down: false)
    }

    /// Taken off the window, where a finger still down never lifts for it.
    func forgetFingers() {
        use.fingerIsDown = false
    }

    func gestureRecognizer(
        _: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
    ) -> Bool {
        true
    }
}
