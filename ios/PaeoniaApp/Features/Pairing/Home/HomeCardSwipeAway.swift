import SwiftUI
import UIKit

extension View {
    /// Lets the person swipe this Us tab card toward the trailing edge to run `action`, which
    /// moves the card under the other cards or hides it. VoiceOver offers it as an action named
    /// `name` on the card's elements.
    func homeCardSwipesAway(
        _ name: LocalizedStringResource,
        perform action: @escaping @MainActor () async -> Void
    ) -> some View {
        modifier(HomeCardSwipeAway(name: name, action: action))
    }
}

/// The card follows the finger. Let go past half its width, or with a flick, and it slides off
/// before `action` runs. Otherwise it springs back.
private struct HomeCardSwipeAway: ViewModifier {
    let name: LocalizedStringResource
    let action: @MainActor () async -> Void

    /// How far the card has moved toward the trailing edge.
    @State private var travel: CGFloat = 0
    /// True from the first move until the card is back in place, also while it springs back.
    @State private var isSwiped = false
    @State private var width: CGFloat = 0
    @State private var swipes = 0
    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        content
            .environment(\.homeCardIsSwiped, isSwiped)
            .offset(x: travel)
            .opacity(width > 0 ? 1 - 0.5 * min(travel / width, 1) : 1)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .gesture(HomeCardSwipe(
                isRightToLeft: layoutDirection == .rightToLeft, onChange: follow, onEnd: release
            ))
            .accessibilityAction(named: Text(name), swipeAway)
            // `action` takes the card away. One still here after it, such as when the action
            // failed, comes back.
            .task(id: swipes) {
                guard swipes > 0, (try? await Task.sleep(for: .seconds(0.6))) != nil else { return }
                springBack()
            }
    }

    private func follow(_ travel: CGFloat) {
        isSwiped = true
        self.travel = travel
    }

    private func springBack() {
        withAnimation(PaeoniaMotion.dragRelease) {
            travel = 0
        } completion: {
            if travel == 0 { isSwiped = false }
        }
    }

    private func release(travel: CGFloat, velocity: CGFloat) {
        let landing = travel + velocity * 0.15
        guard width > 0, landing > width / 2 else {
            springBack()
            return
        }
        withAnimation(PaeoniaMotion.dragRelease) {
            self.travel = width
        } completion: {
            swipeAway()
        }
    }

    private func swipeAway() {
        swipes += 1
        Task { await action() }
    }
}

/// A one-finger pan that starts only when the finger moves more toward the trailing edge than up
/// or down. Reports the travel toward the trailing edge, never below zero. Against the other
/// gestures on the Us tab:
/// - The page's scroll and pull to refresh wait for it to fail.
/// - Two fingers belong to the map's pinch (`HomeMapGesture`), so it never starts with two.
/// - Once it starts, UIKit cancels the touch in the card's buttons, so a swipe never also taps.
private struct HomeCardSwipe: UIGestureRecognizerRepresentable {
    let isRightToLeft: Bool
    let onChange: (CGFloat) -> Void
    let onEnd: (_ travel: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func updateUIGestureRecognizer(_: UIPanGestureRecognizer, context: Context) {
        context.coordinator.trailing = isRightToLeft ? -1 : 1
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context: Context) {
        let trailing = context.coordinator.trailing
        let travel = max(pan.translation(in: nil).x * trailing, 0)
        switch pan.state {
        case .began, .changed:
            onChange(travel)
        case .ended:
            onEnd(travel, pan.velocity(in: nil).x * trailing)
        default:
            onEnd(0, 0)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// 1 when the trailing edge is on the right, -1 when it is on the left.
        var trailing: CGFloat = 1

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, pan.numberOfTouches == 1 else { return false }
            let velocity = pan.velocity(in: nil)
            return velocity.x * trailing > abs(velocity.y)
        }

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            (other.view as? UIScrollView)?.panGestureRecognizer === other
        }
    }
}
