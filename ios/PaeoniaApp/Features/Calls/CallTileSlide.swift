import SwiftUI

/// Slides a picture of a phone's second camera in from beyond the screen's nearer end along its longer
/// side, or out the way it came, while the pictures that stay move and grow into their new places in the
/// same spring (`PaeoniaMotion.callSlide`). On this person's screen their back camera comes up from the
/// bottom into its tile, and the partner's comes down from the top. A turned phone splits its stage along
/// the screen's longer side too, so it slides from the side the picture sits on as the person sees it.
/// A camera still starting slides in under its cover. A picture that leaves keeps its last frame until it
/// is out of sight.
struct CallTileSlide: ViewModifier, Animatable {
    var offset: CGSize

    var animatableData: CGSize.AnimatableData {
        get { offset.animatableData }
        set { offset.animatableData = newValue }
    }

    /// Every step lays the picture out again, as `CallTilePlacement` does, because the video inside is a
    /// UIKit view.
    func body(content: Content) -> some View {
        content.offset(offset)
    }

    static func transition(of frame: CGRect, in stage: CGSize) -> AnyTransition {
        .modifier(active: Self(offset: offset(of: frame, in: stage)), identity: Self(offset: .zero))
    }

    /// How far `frame`, on screen, moves to lie just past the end of `stage` that is nearer to it along the
    /// stage's longer side.
    static func offset(of frame: CGRect, in stage: CGSize) -> CGSize {
        if stage.height >= stage.width {
            let height = frame.midY < stage.height / 2 ? -frame.maxY : stage.height - frame.minY
            return CGSize(width: 0, height: height)
        }
        let width = frame.midX < stage.width / 2 ? -frame.maxX : stage.width - frame.minX
        return CGSize(width: width, height: 0)
    }
}
