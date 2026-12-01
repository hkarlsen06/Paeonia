import QuartzCore
import UIKit

/// A lane's frames that change between cut and uncut, or from one cut to another, as when the partner's lone
/// camera leaves this screen's strip and fills the screen. A cut picture is the largest centered window of the
/// camera's uncut one (`CallCameraCrop.window`), so the first frame of the other kind draws scaled until what both
/// show sits where the frame before drew it, and then eases to its own framing with the call's spring. Without it
/// the face changed size in one frame. Reduce Motion fades instead.
nonisolated struct CallReframe: Equatable, Sendable {
    /// Width over height of a picture as it stands upright, whether its view shows it whole or fills, and
    /// whether it is cut.
    struct Picture: Equatable, Sendable {
        var shape: CGFloat
        var showsWhole: Bool
        var isCut: Bool
    }

    let old: Picture
    let new: Picture
    /// The shape of the camera's uncut picture, of which a cut one is a window: the uncut picture's own, or
    /// between two cuts the `camera`'s whole picture as the new one stands.
    let uncut: CGFloat

    init(_ old: Picture, _ new: Picture, camera: CGFloat) {
        self.old = old
        self.new = new
        uncut = !old.isCut ? old.shape : !new.isCut ? new.shape : camera
    }

    /// How much larger than its own framing the new picture first draws in a view of `size`.
    func scale(in size: CGSize) -> CGFloat {
        let before = uncutWidth(old, in: size), after = uncutWidth(new, in: size)
        guard before > 0, after > 0 else { return 1 }
        return before / after
    }

    /// How wide the uncut picture draws, of which `picture` draws a window.
    private func uncutWidth(_ picture: Picture, in size: CGSize) -> CGFloat {
        guard picture.shape > 0, uncut > 0 else { return 0 }
        let drawn = picture.showsWhole
            ? min(size.width, size.height * picture.shape)
            : max(size.width, size.height * picture.shape)
        return drawn / min(1, picture.shape / uncut)
    }

    /// Plays the change on `layer`, whose sublayers draw the picture in `size`.
    @MainActor
    func play(on layer: CALayer, in size: CGSize) {
        layer.removeAnimation(forKey: Self.key)
        if UIAccessibility.isReduceMotionEnabled {
            let fade = CATransition()
            fade.type = .fade
            fade.duration = 0.2
            layer.add(fade, forKey: Self.key)
            return
        }
        let scale = scale(in: size)
        guard abs(scale - 1) > 0.005 else { return }
        // The call's spring (`PaeoniaMotion.callSlide`).
        let ease = CASpringAnimation(perceptualDuration: 0.35, bounce: 0)
        ease.keyPath = "sublayerTransform.scale"
        ease.fromValue = scale
        ease.toValue = 1
        ease.duration = ease.settlingDuration
        layer.add(ease, forKey: Self.key)
    }

    private static let key = "reframe"
}
