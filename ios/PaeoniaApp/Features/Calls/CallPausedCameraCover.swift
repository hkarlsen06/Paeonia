import SwiftUI

/// Blurs a paused camera's last frame under a pause symbol and says so, or shows the symbol alone where the
/// words don't fit, such as in a small preview or at a large text size.
struct CallPausedCameraCover: View {
    let text: Text

    var body: some View {
        // The material blurs the video under it, which is a UIKit view that a SwiftUI blur can't reach.
        Rectangle()
            .fill(.ultraThinMaterial)
            .overlay {
                ViewThatFits(in: .vertical) {
                    VStack(spacing: PaeoniaSpacing.space8) {
                        symbol
                        text
                            .font(PaeoniaTypography.caption)
                            .multilineTextAlignment(.center)
                    }
                    .padding(PaeoniaSpacing.space8)
                    symbol
                }
                .foregroundStyle(.white)
            }
            .transition(.opacity)
    }

    private var symbol: some View {
        Image(systemName: "pause.fill")
            .font(.system(size: 22, weight: .semibold))
            .accessibilityHidden(true)
    }
}
