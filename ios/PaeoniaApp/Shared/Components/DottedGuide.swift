import SwiftUI

extension Shape {
    /// A faint dotted outline over a canvas that suggests what to draw. It takes no
    /// touches, and VoiceOver skips it.
    package func dottedGuide() -> some View {
        stroke(
            .paeoniaTextTertiary.paeoniaShade(.medium),
            style: StrokeStyle(
                lineWidth: PaeoniaRadius.strokeEmphasis,
                lineCap: .round,
                lineJoin: .round,
                dash: [6, 4]
            )
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
