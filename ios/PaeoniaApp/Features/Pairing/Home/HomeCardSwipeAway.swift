import SwiftUI
import UIKit

extension View {
    /// Lets the person swipe this Us tab card to the left to run `action`, which moves the card
    /// under the other cards or hides it, like a swipe to delete. VoiceOver offers it as an action
    /// named `name` on the card's elements.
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

    /// The way a card leaves, as a swipe to delete does.
    private let direction = ThreadChatSwipeDirection.left

    /// How far the card has moved toward `direction`.
    @State private var travel: CGFloat = 0
    /// True from the first move until the card is back in place, also while it springs back.
    @State private var isSwiped = false
    @State private var width: CGFloat = 0
    @State private var swipes = 0

    func body(content: Content) -> some View {
        content
            .environment(\.homeCardIsSwiped, isSwiped)
            .offset(x: direction.sign * travel)
            .opacity(width > 0 ? 1 - 0.5 * min(travel / width, 1) : 1)
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { width = $0 }
            .gesture(HomeCardSwipe(direction: direction, onChange: follow, onEnd: release))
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

/// A one-finger pan that starts only when the finger moves mostly toward `direction`, judged as
/// the chat's swipes judge it. Reports the travel that way, never below zero. Against the other
/// gestures on the Us tab:
/// - A swipe from the right edge of the screen opens the couple chat (`CoupleChatEdgeSwipe`),
///   which this swipe waits for, as a list's swipe waits for the system's back swipe.
/// - The page's scroll and pull to refresh wait for this swipe to fail.
/// - Two fingers belong to the map's pinch (`HomeMapGesture`), so it never starts with two.
/// - Once it starts, UIKit cancels the touch in the card's buttons, so a swipe never also taps.
private struct HomeCardSwipe: UIGestureRecognizerRepresentable {
    let direction: ThreadChatSwipeDirection
    let onChange: (CGFloat) -> Void
    let onEnd: (_ travel: CGFloat, _ velocity: CGFloat) -> Void

    func makeCoordinator(converter _: CoordinateSpaceConverter) -> Coordinator {
        Coordinator(direction: direction)
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let pan = UIPanGestureRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        return pan
    }

    func handleUIGestureRecognizerAction(_ pan: UIPanGestureRecognizer, context _: Context) {
        let travel = max(direction.sign * pan.translation(in: nil).x, 0)
        switch pan.state {
        case .began, .changed:
            onChange(travel)
        case .ended:
            onEnd(travel, direction.sign * pan.velocity(in: nil).x)
        default:
            onEnd(0, 0)
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let direction: ThreadChatSwipeDirection

        init(direction: ThreadChatSwipeDirection) {
            self.direction = direction
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard let pan = recognizer as? UIPanGestureRecognizer, pan.numberOfTouches == 1 else { return false }
            let velocity = pan.velocity(in: nil)
            return ThreadChatPanGestureResolver.hasDirectionalHorizontalIntent(
                velocity: CGSize(width: velocity.x, height: velocity.y), direction: direction
            )
        }

        func gestureRecognizer(
            _: UIGestureRecognizer,
            shouldBeRequiredToFailBy other: UIGestureRecognizer
        ) -> Bool {
            (other.view as? UIScrollView)?.panGestureRecognizer === other
        }
    }
}

private extension ThreadChatSwipeDirection {
    /// Turns a distance along the x axis into one along this direction.
    var sign: CGFloat {
        switch self {
        case .left: -1
        case .right: 1
        }
    }
}
