import SwiftUI
import UIKit.UIGestureRecognizerSubclass

/// What a gesture on the story editor's canvas acts on. It is picked when the gesture starts and
/// kept until every finger lifts.
enum StoryCanvasTarget: Equatable {
    case words(UUID)
    case media
}

enum StoryCanvasPhase {
    case began
    case changed
    case ended
    /// The gesture stopped without the person letting go, such as a call, or a second finger
    /// turning it into another gesture. Nothing it would do on release happens.
    case cancelled
}

/// The canvas's gestures, each reported with a `StoryCanvasPhase`. A tap only ends. Points
/// named `point`, `start` and `location` are on the stage, except where a comment says the window.
enum StoryCanvasEvent {
    case tap(point: CGPoint, target: StoryCanvasTarget)
    /// One finger moves words. `windowLocation` is the finger, for the bin.
    case move(UUID, translation: CGSize, windowLocation: CGPoint)
    /// One finger pulls the media down, in window points, which do not move with the media.
    case pull(translation: CGFloat, velocity: CGFloat)
    /// Two fingers on words: how much they spread and twist, and how far their middle moved.
    case resize(UUID, StoryWordChange)
    /// Two fingers on the media: how much they spread, and their middle at the start and now.
    case crop(scale: CGFloat, start: CGPoint, location: CGPoint)
}

/// What two fingers did to placed words since they started.
struct StoryWordChange {
    var scale: CGFloat = 1
    /// Clockwise.
    var rotation = Angle.zero
    var translation = CGSize.zero
}

/// Where a finger takes placed words, in window points.
struct StoryWordArea: Equatable {
    let id: UUID
    let frame: CGRect
}

/// Every touch on the canvas, in one place. A tap, a one-finger pan, a pinch and a twist share one
/// coordinator, which picks each gesture's target and tells the editor what happens. The pinch
/// and the twist are one two-finger gesture, which starts when either does. UIKit reports a
/// gesture that stops early as cancelled, so nothing stays half done.
struct StoryCanvasGestureSurface: UIViewRepresentable {
    /// Placed words, topmost last.
    let wordAreas: [StoryWordArea]
    let isEnabled: Bool
    let onEvent: (StoryCanvasEvent, StoryCanvasPhase) -> Void

    /// A touch this close to the left edge of the window that is not on words belongs to the
    /// composer's close swipe.
    static let edgeWidth: CGFloat = 24

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        context.coordinator.install(on: view)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.wordAreas = wordAreas
        context.coordinator.onEvent = onEvent
        // Turning a recognizer off mid-gesture cancels it, and the cancel changes the editor's
        // state, which can't happen during this update.
        let isEnabled = isEnabled
        DispatchQueue.main.async {
            for recognizer in view.gestureRecognizers ?? [] where recognizer.isEnabled != isEnabled {
                recognizer.isEnabled = isEnabled
            }
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        /// What the fingers on the canvas are doing. The pan owns a move or a pull, two fingers
        /// own a resize or a crop, and only the owner's end finishes it.
        private enum Session {
            case none
            case moving(UUID)
            case pulling
            case resizing(UUID)
            case cropping
            /// The gesture ended while a finger stays down. That finger does nothing more.
            case spent
        }

        var wordAreas: [StoryWordArea] = []
        var onEvent: (StoryCanvasEvent, StoryCanvasPhase) -> Void = { _, _ in }

        private let tap = UITapGestureRecognizer()
        private let pan = UIPanGestureRecognizer()
        private let pinch = StoryPinchRecognizer()
        private let twist = UIRotationGestureRecognizer()
        private var session = Session.none
        private var panTarget = StoryCanvasTarget.media
        private var isPanning = false
        private var isPinching = false
        private var isTwisting = false
        /// The spread and the twist so far, kept while the other recognizer of the two runs on.
        private var spread: CGFloat = 1
        private var turn: CGFloat = 0
        /// The tap's finger and where it landed. A tap reports where it landed, not where it lifted.
        private weak var tapTouch: UITouch?
        private var tapStart = CGPoint.zero
        /// Where the two fingers' middle started, on the stage and in the window. The stage moves
        /// while a pull springs back, so the fingers' travel is measured in the window.
        private var pinchStart = (stage: CGPoint.zero, window: CGPoint.zero)

        /// A pinch reaches words this far around them, since two fingers rarely both land on a
        /// line of words.
        private static let pinchReach: CGFloat = 24
        /// A tap that travels further than this was a short swipe.
        private static let tapSlop: CGFloat = 12

        func install(on view: UIView) {
            tap.addTarget(self, action: #selector(tapped))
            pan.addTarget(self, action: #selector(panned))
            pinch.addTarget(self, action: #selector(twoFingersMoved))
            twist.addTarget(self, action: #selector(twoFingersMoved))
            pan.maximumNumberOfTouches = 1
            // A pinch, a twist or a drag that ends where it started is never a tap.
            tap.require(toFail: pan)
            tap.require(toFail: pinch)
            tap.require(toFail: twist)
            for recognizer in [tap, pan, pinch, twist] as [UIGestureRecognizer] {
                recognizer.delegate = self
                view.addGestureRecognizer(recognizer)
            }
        }

        private func words(at windowPoint: CGPoint, reach: CGFloat = 0) -> UUID? {
            wordAreas.last { $0.frame.insetBy(dx: -reach, dy: -reach).contains(windowPoint) }?.id
        }

        private func target(at windowPoint: CGPoint) -> StoryCanvasTarget {
            words(at: windowPoint).map(StoryCanvasTarget.words) ?? .media
        }

        private var isTransforming: Bool {
            isPinching || isTwisting
        }

        /// Words under either of two fingers, or the media.
        private func twoFingerTarget(_ recognizer: UIGestureRecognizer) -> StoryCanvasTarget {
            let touched = (0 ..< recognizer.numberOfTouches).lazy
                .compactMap { self.words(at: recognizer.location(ofTouch: $0, in: nil), reach: Self.pinchReach) }
                .first
            return touched.map(StoryCanvasTarget.words) ?? .media
        }

        // MARK: Delegate

        /// The pan's first finger picks what it moves. A finger at the left edge that is not on
        /// words is left to the composer's close swipe.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            if recognizer === tap, tap.numberOfTouches == 0 {
                tapTouch = touch
                tapStart = touch.location(in: nil)
            }
            guard recognizer === pan, pan.numberOfTouches == 0 else { return true }
            let point = touch.location(in: nil)
            let target = target(at: point)
            if target == .media, point.x <= StoryCanvasGestureSurface.edgeWidth { return false }
            panTarget = target
            return true
        }

        /// One finger starts nothing while two are down or a pinch has just ended. Words move
        /// any way, and the media only starts a pull that goes down.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard recognizer === pan else { return true }
            guard case .none = session, !isTransforming, pinch.numberOfTouches < 2 else { return false }
            guard panTarget == .media else { return true }
            let translation = pan.translation(in: nil)
            return translation.y > abs(translation.x)
        }

        /// The pan, the pinch and the twist run together. The tap waits for all three to fail.
        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            let together: [UIGestureRecognizer] = [pan, pinch, twist]
            return together.contains { $0 === recognizer } && together.contains { $0 === other }
        }

        // MARK: Actions

        @objc private func tapped() {
            guard tap.state == .ended, let view = tap.view else { return }
            let lift = tapTouch?.location(in: nil) ?? tapStart
            guard hypot(lift.x - tapStart.x, lift.y - tapStart.y) <= Self.tapSlop else { return }
            onEvent(.tap(point: tap.location(in: view), target: target(at: tap.location(in: nil))), .ended)
        }

        @objc private func panned() {
            switch pan.state {
            case .began:
                isPanning = true
                guard case .none = session else { return }
                switch panTarget {
                case let .words(id):
                    session = .moving(id)
                    onEvent(.move(id, translation: .zero, windowLocation: pan.location(in: nil)), .began)
                case .media:
                    session = .pulling
                    onEvent(.pull(translation: 0, velocity: 0), .began)
                }
            case .changed:
                sendPan(.changed)
            case .ended:
                sendPan(.ended)
                isPanning = false
                settle()
            case .cancelled, .failed:
                sendPan(.cancelled)
                isPanning = false
                settle()
            default:
                break
            }
        }

        private func sendPan(_ phase: StoryCanvasPhase) {
            switch session {
            case let .moving(id):
                let translation = pan.translation(in: pan.view)
                onEvent(.move(
                    id, translation: CGSize(width: translation.x, height: translation.y),
                    windowLocation: pan.location(in: nil)
                ), phase)
            case .pulling:
                onEvent(.pull(translation: pan.translation(in: nil).y, velocity: pan.velocity(in: nil).y), phase)
            default:
                break
            }
        }

        /// The pinch's and the twist's actions. Whichever begins first starts the session, and
        /// the last to end finishes it.
        @objc private func twoFingersMoved(_ recognizer: UIGestureRecognizer) {
            switch recognizer.state {
            case .began:
                let wasTransforming = isTransforming
                setTransforming(recognizer, true)
                guard !wasTransforming else { return }
                pinchStart = (recognizer.location(in: recognizer.view), recognizer.location(in: nil))
                spread = 1
                turn = 0
                beginTwoFingers(recognizer)
            case .changed:
                if pinch.hasLostTouch || recognizer.numberOfTouches < 2 {
                    fingerLifted(from: recognizer)
                } else {
                    sendTwoFingers(.changed, from: recognizer)
                }
            case .ended, .cancelled, .failed:
                let phase: StoryCanvasPhase = recognizer.state == .ended ? .ended : .cancelled
                setTransforming(recognizer, false)
                guard !isTransforming else { return }
                sendTwoFingers(phase, from: recognizer)
                settle()
            default:
                break
            }
        }

        /// The gesture ends here, so a finger put back down elsewhere can't make the words or
        /// the picture jump.
        private func fingerLifted(from recognizer: UIGestureRecognizer) {
            switch session {
            case .resizing, .cropping:
                sendTwoFingers(.ended, from: recognizer)
                session = .spent
            default:
                break
            }
        }

        private func setTransforming(_ recognizer: UIGestureRecognizer, _ isActive: Bool) {
            if recognizer === pinch { isPinching = isActive } else { isTwisting = isActive }
        }

        /// A second finger on moving words changes the same words. On a pull it lets the media go
        /// back and changes the words under the fingers, or crops.
        private func beginTwoFingers(_ recognizer: UIGestureRecognizer) {
            let target: StoryCanvasTarget
            switch session {
            case let .moving(id):
                sendPan(.cancelled)
                target = .words(id)
            case .pulling:
                sendPan(.cancelled)
                // The stage springs back to rest at the window's origin, so the spot under the
                // fingers is where they are in the window.
                pinchStart.stage = pinchStart.window
                target = twoFingerTarget(recognizer)
            case .none:
                target = twoFingerTarget(recognizer)
            default:
                return
            }
            switch target {
            case let .words(id):
                session = .resizing(id)
                onEvent(.resize(id, StoryWordChange()), .began)
            case .media:
                session = .cropping
                onEvent(.crop(scale: 1, start: pinchStart.stage, location: pinchStart.stage), .began)
            }
        }

        private func sendTwoFingers(_ phase: StoryCanvasPhase, from recognizer: UIGestureRecognizer) {
            if isPinching { spread = pinch.scale }
            if isTwisting { turn = twist.rotation }
            let window = recognizer.location(in: nil)
            let travel = CGSize(width: window.x - pinchStart.window.x, height: window.y - pinchStart.window.y)
            switch session {
            case let .resizing(id):
                let change = StoryWordChange(scale: spread, rotation: .radians(Double(turn)), translation: travel)
                onEvent(.resize(id, change), phase)
            case .cropping:
                let start = pinchStart.stage
                let location = CGPoint(x: start.x + travel.width, y: start.y + travel.height)
                onEvent(.crop(scale: spread, start: start, location: location), phase)
            default:
                break
            }
        }

        /// Called when a recognizer ends. Only the gesture's owner finishes it, and a finger
        /// left down keeps the session spent until it lifts.
        private func settle() {
            switch session {
            case .moving, .pulling:
                if !isPanning { session = isTransforming ? .spent : .none }
            case .resizing, .cropping:
                if !isTransforming { session = isPanning ? .spent : .none }
            case .spent:
                if !isPanning, !isTransforming { session = .none }
            case .none:
                break
            }
        }
    }
}

/// A pinch that knows a finger lifted, even when UIKit reports nothing until another lands.
private final class StoryPinchRecognizer: UIPinchGestureRecognizer {
    private(set) var hasLostTouch = false

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        noteLift()
        super.touchesEnded(touches, with: event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
        noteLift()
        super.touchesCancelled(touches, with: event)
    }

    /// Only a finger that leaves a running pinch counts.
    private func noteLift() {
        if state == .began || state == .changed { hasLostTouch = true }
    }

    override func reset() {
        hasLostTouch = false
        super.reset()
    }
}

/// The touch areas of placed words, in window points, which the composer's edge swipe leaves alone.
struct StoryComposerWordAreasKey: PreferenceKey {
    static let defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value += nextValue()
    }
}
