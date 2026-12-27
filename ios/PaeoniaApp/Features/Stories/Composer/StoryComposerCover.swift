import UIKit

/// Slides the composer off the screen as a picture of itself, which the render server moves.
///
/// As a story goes, it joins Us behind the composer and starts to send. When the composer moved
/// itself, each step of the slide waited for that work, so it could stop short of the edge.
final class StoryComposerCover {
    /// The cover's own view controller, once it has appeared.
    weak var controller: UIViewController?

    /// Calls `done` once the picture is off the screen, or at once when the app leaves meanwhile.
    /// Returns false when there is no picture to move.
    func slideOff(done: @escaping () -> Void) -> Bool {
        guard let view = controller?.viewIfLoaded, let container = view.superview,
              let picture = view.snapshotView(afterScreenUpdates: false) else { return false }
        // It stays off the edge until the cover goes, which takes the picture with it.
        picture.frame = view.frame.offsetBy(dx: view.bounds.width, dy: 0)
        container.addSubview(picture)
        view.isHidden = true

        // `PaeoniaMotion.standardCurve`, for a layer.
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = -view.bounds.width
        slide.toValue = 0
        slide.duration = PaeoniaMotion.motionSlow
        slide.timingFunction = CAMediaTimingFunction(controlPoints: 0.65, 0, 0.35, 1)
        slide.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
        CATransaction.begin()
        CATransaction.setCompletionBlock(done)
        picture.layer.add(slide, forKey: "slideOff")
        CATransaction.commit()
        return true
    }
}
