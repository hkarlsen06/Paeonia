import SwiftUI

/// The shadow a picture of the call casts, drawn from its rounded shape alone and only once for each shape. A
/// `.shadow` on a view that holds live video made the compositor draw the video offscreen and blur it on every
/// frame. Put it behind the clipped picture, inside any turn and fade the picture has.
struct CallShapeShadow: View {
    let corners: RectangleCornerRadii
    let radius: CGFloat
    /// How far down the screen the shadow falls.
    let y: CGFloat
    /// The picture's turn, which the shadow undoes so it still falls straight down the screen.
    var degrees: Double = 0

    var body: some View {
        // A canvas draws only inside its frame, so it reaches past the picture as far as the blur does.
        let margin = 2 * radius + abs(y)
        let angle = degrees * .pi / 180
        Canvas { context, size in
            let picture = CGRect(origin: .zero, size: size).insetBy(dx: margin, dy: margin)
            context.addFilter(.shadow(
                color: .black.opacity(0.35), radius: radius, x: y * sin(angle), y: y * cos(angle),
                options: .shadowOnly))
            context.fill(
                UnevenRoundedRectangle(cornerRadii: corners, style: .continuous).path(in: picture),
                with: .color(.black))
        }
        .padding(-margin)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension CallShapeShadow {
    init(cornerRadius: CGFloat, radius: CGFloat, y: CGFloat) {
        self.init(
            corners: RectangleCornerRadii(
                topLeading: cornerRadius, bottomLeading: cornerRadius, bottomTrailing: cornerRadius,
                topTrailing: cornerRadius),
            radius: radius, y: y)
    }
}
