import SwiftUI
import UIKit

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
    /// Two fingers on words: how much they spread and how far their middle moved.
    case resize(UUID, scale: CGFloat, translation: CGSize)
    /// Two fingers on the media: how much they spread, and their middle at the start and now.
    case crop(scale: CGFloat, start: CGPoint, location: CGPoint)
}

/// Where a finger takes placed words, in window points.
struct StoryWordArea: Equatable {
    let id: UUID
    let frame: CGRect
}

/// Every touch on the canvas, in one place. A tap, a one-finger pan and a pinch share one
/// coordinator, which picks each gesture's target and tells the editor what happens. UIKit
/// reports a gesture that stops early as cancelled, so nothing stays half done.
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
        // Turning a recognizer off mid-gesture cancels it, so a mode change ends the gesture.
        for recognizer in view.gestureRecognizers ?? [] where recognizer.isEnabled != isEnabled {
            recognizer.isEnabled = isEnabled
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private enum Session {
            case none
            case moving(UUID)
            case pulling
            case resizing(UUID, start: CGPoint)
            case cropping(start: CGPoint)
            /// The gesture ended while a finger stays down. That finger does nothing more.
            case spent
        }

        var wordAreas: [StoryWordArea] = []
        var onEvent: (StoryCanvasEvent, StoryCanvasPhase) -> Void = { _, _ in }

        private let tap = UITapGestureRecognizer()
        private let pan = UIPanGestureRecognizer()
        private let pinch = UIPinchGestureRecognizer()
        private var session = Session.none
        private var panTarget = StoryCanvasTarget.media
        private var isPanning = false
        private var isPinching = false

        /// A pinch reaches words this far around them, since two fingers rarely both land on a
        /// line of words.
        private static let pinchReach: CGFloat = 24

        func install(on view: UIView) {
            tap.addTarget(self, action: #selector(tapped))
            pan.addTarget(self, action: #selector(panned))
            pinch.addTarget(self, action: #selector(pinched))
            pan.maximumNumberOfTouches = 1
            // A pinch or a drag that ends where it started is never a tap.
            tap.require(toFail: pan)
            tap.require(toFail: pinch)
            for recognizer in [tap, pan, pinch] as [UIGestureRecognizer] {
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

        // MARK: Delegate

        /// The pan's first finger picks what it moves. A finger at the left edge that is not on
        /// words is left to the composer's close swipe.
        func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            guard recognizer === pan, pan.numberOfTouches == 0 else { return true }
            let point = touch.location(in: nil)
            let target = target(at: point)
            if target == .media, point.x <= StoryCanvasGestureSurface.edgeWidth { return false }
            panTarget = target
            return true
        }

        /// Words move any way. The media only starts a pull that goes down.
        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard recognizer === pan, panTarget == .media else { return true }
            let translation = pan.translation(in: nil)
            return translation.y > abs(translation.x)
        }

        func gestureRecognizer(
            _ recognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer
        ) -> Bool {
            (recognizer === pan && other === pinch) || (recognizer === pinch && other === pan)
        }

        // MARK: Actions

        @objc private func tapped() {
            guard tap.state == .ended, let view = tap.view else { return }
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

        @objc private func pinched() {
            guard let view = pinch.view else { return }
            switch pinch.state {
            case .began:
                isPinching = true
                beginPinch(at: pinch.location(in: view))
            case .changed:
                // With a finger lifted, the middle jumps to the other finger.
                guard pinch.numberOfTouches >= 2 else { return }
                sendPinch(.changed, location: pinch.location(in: view))
            case .ended:
                sendPinch(.ended, location: pinch.location(in: view))
                isPinching = false
                settle()
            case .cancelled, .failed:
                sendPinch(.cancelled, location: pinch.location(in: view))
                isPinching = false
                settle()
            default:
                break
            }
        }

        /// A second finger on moving words sizes the same words. On a pull it lets the media go
        /// back and crops instead. Otherwise the words under either finger, or the media.
        private func beginPinch(at start: CGPoint) {
            let target: StoryCanvasTarget
            switch session {
            case let .moving(id):
                sendPan(.cancelled)
                target = .words(id)
            case .pulling:
                sendPan(.cancelled)
                target = .media
            case .none:
                let touched = (0 ..< pinch.numberOfTouches).lazy
                    .compactMap { self.words(at: self.pinch.location(ofTouch: $0, in: nil), reach: Self.pinchReach) }
                    .first
                target = touched.map(StoryCanvasTarget.words) ?? .media
            default:
                return
            }
            switch target {
            case let .words(id):
                session = .resizing(id, start: start)
                onEvent(.resize(id, scale: 1, translation: .zero), .began)
            case .media:
                session = .cropping(start: start)
                onEvent(.crop(scale: 1, start: start, location: start), .began)
            }
        }

        private func sendPinch(_ phase: StoryCanvasPhase, location: CGPoint) {
            switch session {
            case let .resizing(id, start):
                let translation = CGSize(width: location.x - start.x, height: location.y - start.y)
                onEvent(.resize(id, scale: pinch.scale, translation: translation), phase)
            case let .cropping(start):
                onEvent(.crop(scale: pinch.scale, start: start, location: location), phase)
            default:
                break
            }
        }

        /// A gesture ends with its recognizer. The session ends once no finger is left.
        private func settle() {
            session = isPanning || isPinching ? .spent : .none
        }
    }
}

/// The touch areas of placed words, in window points, which the composer's edge swipe leaves alone.
struct StoryComposerWordAreasKey: PreferenceKey {
    static let defaultValue: [CGRect] = []

    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value += nextValue()
    }
}
