import SwiftUI

/// The frame of the full-screen steps around sign-in: the signed-out steps after
/// welcome, and every screen between sign-in and the paired app (profile setup, the
/// paywall, pairing, joining and the account notices). It draws the glow background,
/// the narrow column and the side margins. Only the welcome screen shows the logo, so
/// the content gets the whole height and sets its own top spacing. An onboarding
/// screen after sign-in passes its `progress`, and the frame shows the progress bar
/// above the content. The frame stays while its screens swap, so the bar fills from
/// one screen's value to the next.
struct PaeoniaScreenFrame<Content: View>: View {
    /// How far through onboarding the screen is, from 0 to 1. Nil shows no bar.
    var progress: Double?
    @ViewBuilder let content: Content

    var body: some View {
        content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .safeAreaInset(edge: .top, spacing: 0) {
                if let progress {
                    OnboardingProgressBar(fraction: progress)
                        .padding(.top, PaeoniaSpacing.space8)
                        .transition(.opacity)
                }
            }
            .contentMargins(for: .container, edges: .horizontal)
            .paeoniaReadableWidth(PaeoniaSpacing.focusedContentWidth)
            .padding(.bottom, PaeoniaSpacing.space16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(PaeoniaGlowBackground())
    }
}

/// The scrolling content of a screen in `PaeoniaScreenFrame`. Content shorter than
/// the space above the bottom bar sits a little above the middle of it, where the
/// eye lands first. Taller content, such as at large text sizes, scrolls from the top.
struct PaeoniaScreenScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            content
                .padding(.vertical, PaeoniaSpacing.space24)
                .frame(maxWidth: .infinity)
        }
        // Let the first layout place short content. A height read after that layout
        // briefly put the whole step at the top of the screen.
        .defaultScrollAnchor(.paeoniaOpticalCenter, for: .alignment)
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }
}

extension UnitPoint {
    static let paeoniaOpticalCenter = UnitPoint(x: 0.5, y: 0.4)
}

extension View {
    /// Grows the view to `height` and sets its content a little above the middle:
    /// two fifths of the free space above it and three fifths below. A geometric
    /// middle looks low on a phone, because the bottom bar weighs the screen down.
    func paeoniaOpticallyCentered(in height: CGFloat) -> some View {
        frame(
            maxWidth: .infinity,
            minHeight: height,
            alignment: Alignment(horizontal: .center, vertical: .paeoniaOpticalCenter)
        )
    }
}

private extension VerticalAlignment {
    enum PaeoniaOpticalCenter: AlignmentID {
        static func defaultValue(in dimensions: ViewDimensions) -> CGFloat {
            dimensions.height * UnitPoint.paeoniaOpticalCenter.y
        }
    }

    static let paeoniaOpticalCenter = VerticalAlignment(PaeoniaOpticalCenter.self)
}
