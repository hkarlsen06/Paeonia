import SwiftUI

struct PaeoniaBannerSurface: ViewModifier {
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    /// The tab bar's corners, so a banner at its 60 pt minimum height is a capsule like the bar
    /// it sits above, and a taller one keeps the same corners.
    @ViewBuilder
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
        if reduceTransparency || contrast == .increased {
            content
                .background(.paeoniaSurfacePrimary, in: shape)
                .overlay {
                    shape.strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
                        .allowsHitTesting(false)
                }
        } else {
            content.glassEffect(.regular.tint(Color.paeoniaBackgroundSecondary.paeoniaShade(.medium)), in: shape)
        }
    }
}
