import SwiftUI

extension View {
    /// Puts the screen background behind a pinned bottom bar, with a short fade at its
    /// top edge, so content that scrolls under the bar doesn't show through its buttons.
    /// The fade has a fixed height, so a tall bar at large text sizes stays solid.
    package func onboardingBottomBarFade() -> some View {
        modifier(OnboardingBottomBarFade())
    }
}

/// Drawn as a fill rather than a background view: a hidden background view still left an
/// unlabelled element over the bar in the accessibility tree.
private struct OnboardingBottomBarFade: ViewModifier {
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .background(
                LinearGradient(
                    stops: [
                        .init(color: .paeoniaBackgroundPrimary.opacity(0), location: 0),
                        .init(color: .paeoniaBackgroundPrimary, location: fadeEnd),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                ignoresSafeAreaEdges: .all
            )
    }

    /// The fade's end as a share of the bar, which the fill stretches over.
    private var fadeEnd: CGFloat {
        height > 0 ? min(1, PaeoniaSpacing.space12 / height) : 0
    }
}
