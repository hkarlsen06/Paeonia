import SwiftUI

/// The plum background of the welcome screen and the screens before pairing, with a soft petal
/// glow from the top as ambient light. Static, so it is comfortable with Reduce
/// Motion and never competes with the content. Screens that follow each other use
/// it so only their content changes between them.
package struct PaeoniaGlowBackground: View {
    /// Measured from the middle of the top edge, so a narrower view that reaches the top of the screen
    /// draws the same light there.
    package static var glow: RadialGradient {
        RadialGradient(
            colors: [PaeoniaPalette.petalLight.paeoniaShade(.subtle), .clear],
            center: .top,
            startRadius: 0,
            endRadius: 380
        )
    }

    package init() {
    }

    package var body: some View {
        ZStack {
            Color.paeoniaBackgroundPrimary

            Self.glow
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}
