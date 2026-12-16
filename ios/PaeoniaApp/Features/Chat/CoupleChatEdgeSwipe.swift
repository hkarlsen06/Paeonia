import MapKit
import MapLibre
import PencilKit
import RealityKit
import SwiftUI
import UIKit

/// A swipe that starts at one edge of the screen and moves away from it. It sits on the window,
/// because the tabs are UIKit containers with SwiftUI inside, and takes only touches on that
/// window's screens, never on a sheet over them. At the edge it wins over the scrolling,
/// dragging and buttons under the finger, as the system's back swipe does.
struct CoupleChatEdgeSwipe: UIViewRepresentable {
    enum Edge {
        /// Opens the chat over the screens.
        case right
        /// Closes the chat that covers them.
        case left
    }

    /// A touch this close to the edge can start the swipe. The finger lands about this far in
    /// when it comes in from the side of the phone.
    static let edgeWidth: CGFloat = 24

    let edge: Edge
    /// The window it sits on, such as the call's over the app's, or nil for this view's own.
    var window: UIWindow?
    let isEnabled: Bool
    /// How far from the edge a touch can start the swipe.
    var reach = edgeWidth
    let onBegan: () -> Void
    /// How far from the edge the finger has come.
    let onChanged: (CGFloat) -> Void
    /// The finger left. Says how far from the edge it was, counting where its speed would carry it.
    let onEnded: (CGFloat) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(edge: edge)
    }

    func makeUIView(context _: Context) -> UIView {
        let view = UIView(frame: .zero)
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        context.coordinator.onBegan = onBegan
        context.coordinator.onChanged = onChanged
        context.coordinator.onEnded = onEnded
        context.coordinator.isEnabled = isEnabled
        context.coordinator.reach = reach
        // The window is there once this view is in it.
        DispatchQueue.main.async {
            context.coordinator.install(on: window ?? uiView.window)
        }
    }

    static func dismantleUIView(_: UIView, coordinator: Coordinator) {
        coordinator.remove()
    }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let edge: Edge
        var reach = CoupleChatEdgeSwipe.edgeWidth
        var onBegan: () -> Void = {}
        var onChanged: (CGFloat) -> Void = { _ in }
        var onEnded: (CGFloat) -> Void = { _ in }
        var isEnabled = false {
            didSet { recognizer?.isEnabled = isEnabled }
        }
        /// The screens this swipe works on. A sheet or cover is outside it.
        private weak var screens: UIView?
        private var recognizer: UIPanGestureRecognizer?

        /// Moving away from the right edge is moving left.
        private var away: CGFloat { edge == .right ? -1 : 1 }

        init(edge: Edge) {
            self.edge = edge
        }

        func install(on window: UIWindow?) {
            guard let window, recognizer?.view !== window else { return }
            remove()
            screens = window.rootViewController?.view
            let recognizer = UIPanGestureRecognizer(target: self, action: #selector(handle(_:)))
            recognizer.maximumNumberOfTouches = 1
            recognizer.delegate = self
            recognizer.isEnabled = isEnabled
            window.addGestureRecognizer(recognizer)
            self.recognizer = recognizer
        }

        func remove() {
            guard let recognizer else { return }
            recognizer.view?.removeGestureRecognizer(recognizer)
            self.recognizer = nil
        }

        @objc private func handle(_ recognizer: UIPanGestureRecognizer) {
            let distance = away * recognizer.translation(in: nil).x
            switch recognizer.state {
            case .began:
                onBegan()
                onChanged(max(0, distance))
            case .changed:
                onChanged(max(0, distance))
            case .ended:
                onEnded(distance + away * recognizer.velocity(in: nil).x * 0.15)
            case .cancelled, .failed:
                onEnded(0)
            default:
                break
            }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            let point = touch.location(in: nil)
            guard touch.type == .direct, let screens, let window = screens.window, let view = touch.view,
                view.isDescendant(of: screens)
            else { return false }
            switch edge {
            case .right:
                // A drawing, a map, a game's 3D scene or board, and a slider keep a drag that
                // starts on them, even at the edge.
                guard point.x >= window.bounds.maxX - reach, !GameDragRegionView.holds(point, in: window)
                else { return false }
                return !touch.startsInView { view in
                    (view is PKCanvasView && view.isUserInteractionEnabled) || view is MKMapView
                        || view is MLNMapView || view is ARView || view is UISlider
                }
            case .left:
                // A screen pushed inside the chat, such as a report, keeps the system's back swipe.
                let stack = sequence(first: view as UIResponder, next: \.next)
                    .first { $0 is UINavigationController } as? UINavigationController
                return point.x <= window.bounds.minX + reach && (stack?.viewControllers.count ?? 0) <= 1
            }
        }

        /// The finger moves mostly away from the edge. A drag up or down at the edge still scrolls.
        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: nil)
            return ThreadChatPanGestureResolver.hasDirectionalHorizontalIntent(
                velocity: CGSize(width: velocity.x, height: velocity.y),
                direction: edge == .right ? .left : .right
            )
        }

        /// A drag under the finger waits until this swipe has failed. SwiftUI's own gestures,
        /// such as an Us tab card's swipe button, are not pans, so this holds back every
        /// recognizer in the content but taps and long presses. Only a touch at the edge
        /// reaches this swipe, so nothing else waits.
        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            !(otherGestureRecognizer.view is UIWindow)
                && !(otherGestureRecognizer is UITapGestureRecognizer)
                && !(otherGestureRecognizer is UILongPressGestureRecognizer)
        }
    }
}

/// A window over the app's screens, such as the full call screen, whose right edge pulls the couple
/// chat in as the screens' own does. `stepAside` takes it out of the chat's way when a swipe starts,
/// and says whether it could. `comeBack` puts it back when the swipe ends without opening the chat.
struct CoupleChatWindowAbove {
    let window: UIWindow
    let stepAside: () -> Bool
    let comeBack: () -> Void
}

extension EnvironmentValues {
    @Entry var coupleChatWindowAbove: CoupleChatWindowAbove?
}
