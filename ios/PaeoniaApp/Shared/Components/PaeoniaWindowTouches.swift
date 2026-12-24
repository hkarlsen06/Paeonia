import SwiftUI
import UIKit

/// Observe a touch without claiming it. The button, scroll view or drawing under the finger
/// must receive the same gesture even when that touch ends a decoration.
package struct PaeoniaWindowTouches: UIViewRepresentable {
    package let changed: (Bool) -> Void
    package var detached: () -> Void = {}

    package init(changed: @escaping (Bool) -> Void, detached: @escaping () -> Void = {}) {
        self.changed = changed
        self.detached = detached
    }

    package func makeUIView(context _: Context) -> WatchView {
        let view = WatchView()
        view.isUserInteractionEnabled = false
        return view
    }

    package func updateUIView(_ view: WatchView, context _: Context) {
        view.recognizer.changed = changed
        view.recognizer.detached = detached
    }

    package final class WatchView: UIView {
        fileprivate let recognizer = FingerRecognizer()

        package override func didMoveToWindow() {
            super.didMoveToWindow()
            recognizer.view?.removeGestureRecognizer(recognizer)
            if let window {
                window.addGestureRecognizer(recognizer)
            } else {
                recognizer.detached()
            }
        }
    }
}

private final class FingerRecognizer: UIGestureRecognizer, UIGestureRecognizerDelegate {
    var changed: (Bool) -> Void = { _ in }
    var detached: () -> Void = {}

    init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    override func touchesBegan(_: Set<UITouch>, with _: UIEvent) {
        changed(true)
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
        changed(false)
    }

    func gestureRecognizer(
        _: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith _: UIGestureRecognizer
    ) -> Bool {
        true
    }
}

/// Optional prompts capture this value when the action that invited them ends.
/// A new touch or a trip out of the app makes that offer stale.
@MainActor
package enum AppInteraction {
    package private(set) static var generation = 0

    package static func advance() {
        generation &+= 1
    }
}

package struct AppInteractionObserver: ViewModifier {

    package init() {
    }

    @Environment(\.scenePhase) private var scenePhase

    package func body(content: Content) -> some View {
        content
            .background {
                PaeoniaWindowTouches { down in
                    if down { AppInteraction.advance() }
                }
                .allowsHitTesting(false)
            }
            .onChange(of: scenePhase) { _, phase in
                if phase == .background { AppInteraction.advance() }
            }
    }
}
