import SwiftUI
import UIKit

/// The shadow a picture of the call casts, drawn from its rounded shape alone. A `.shadow` on a view that holds
/// live video made the compositor draw the video offscreen and blur it on every frame. Put it behind the clipped
/// picture, inside any turn and fade the picture has. It is a layer's shadow path, so it reaches past the picture
/// without growing the picture's frame, which VoiceOver and the call sweep read.
struct CallShapeShadow: UIViewRepresentable {
    let corners: RectangleCornerRadii
    let radius: CGFloat
    /// How far down the screen the shadow falls.
    let y: CGFloat
    /// The picture's turn, which the shadow undoes so it still falls straight down the screen.
    var degrees: Double = 0

    func makeUIView(context: Context) -> ShadowView {
        ShadowView()
    }

    func updateUIView(_ view: ShadowView, context: Context) {
        let angle = degrees * .pi / 180
        view.corners = corners
        view.layer.shadowRadius = radius
        view.layer.shadowOffset = CGSize(width: y * sin(angle), height: y * cos(angle))
    }

    final class ShadowView: UIView {
        var corners = RectangleCornerRadii() {
            didSet { if corners != oldValue { setNeedsLayout() } }
        }

        override init(frame: CGRect) {
            super.init(frame: frame)
            isUserInteractionEnabled = false
            accessibilityElementsHidden = true
            layer.shadowColor = UIColor(Color.paeoniaShadow).cgColor
            layer.shadowOpacity = Float(PaeoniaShade.medium.rawValue)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            layer.shadowPath = UnevenRoundedRectangle(cornerRadii: corners, style: .continuous)
                .path(in: bounds).cgPath
        }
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
