import SwiftUI

package nonisolated enum PaeoniaSpacing {
    package static let space2: CGFloat = 2
    package static let space4: CGFloat = 4
    package static let space8: CGFloat = 8
    package static let space12: CGFloat = 12
    package static let space16: CGFloat = 16
    package static let space20: CGFloat = 20
    package static let space24: CGFloat = 24
    package static let space32: CGFloat = 32
    package static let space40: CGFloat = 40

    package static let screenTopSpacing: CGFloat = 24
    package static let sectionSpacing: CGFloat = 24
    package static let cardContentPadding: CGFloat = 16
    package static let buttonHeight: CGFloat = 52
    /// Minimum compact control height. Keep this at the platform's 44-point
    /// touch-target floor even when the visual treatment is intentionally quiet.
    package static let compactButtonHeight: CGFloat = 44

    /// Bottom inset for the small caption labels overlaid at the bottom of the Home
    /// tiles (the map distance and the widget CTA). Tuned to sit on the Apple
    /// Maps watermark line so the two tiles read consistently. Adjust this single
    /// value to nudge both labels together.
    package static let tileCaptionBottomInset: CGFloat = 10

    /// Widest a screen's content column grows. On iPhone the screen is narrower,
    /// so this only matters on iPad, where a phone layout stretched edge to edge
    /// reads badly. A centered column sits clear of the system's side margins, so
    /// `.contentMargins(for: .container)` inside it adds nothing.
    package static let readableContentWidth: CGFloat = 680
    /// Narrower column for the welcome, sign-in, onboarding, paywall, and pairing
    /// screens, where a short stack of copy and buttons should stay phone-sized.
    package static let focusedContentWidth: CGFloat = 430
    /// Narrowest window that gets the wide layout. Every iPad is at least this
    /// wide in landscape and narrower in portrait, so portrait and split-screen
    /// iPads keep the single column, and so does every iPhone, an unfolded
    /// iPhone Duo (951 points) included.
    package static let wideLayoutMinWidth: CGFloat = 1_100
    /// Widest the content grows in the wide iPad layout.
    package static let wideContentWidth: CGFloat = 1_240
}

extension View {
    /// Caps the content at `PaeoniaSpacing.readableContentWidth` and centers it in
    /// the space it was given. Put it on the content inside a scroll view, not on the
    /// scroll view, so the background and scroll edge still reach the screen edges.
    ///
    /// The content keeps its top edge. A lazy stack inside can report a height for a frame
    /// that differs from the one it lays out at, and a centered frame then moved the whole
    /// scrolling list by half the difference for a frame.
    package func paeoniaReadableWidth(
        _ maxWidth: CGFloat = PaeoniaSpacing.readableContentWidth,
        alignment: HorizontalAlignment = .center
    ) -> some View {
        frame(maxWidth: maxWidth, alignment: Alignment(horizontal: alignment, vertical: .top))
            .frame(maxWidth: .infinity, alignment: .top)
    }

    /// A tap target at least 44 points tall for a button label in a compact row. The row
    /// lays out at the label's own height, and the hit area and VoiceOver frame reach into
    /// the padding above and below it. Put it on a button's label.
    package func paeoniaTapTarget() -> some View {
        PaeoniaTapTargetLayout {
            frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
    }
}

/// Choose a full-width screen's columns in its first layout pass. A width reported
/// through state draws the phone layout first on a landscape iPad.
package struct PaeoniaWindowLayout<Content: View>: View {
    package var isWide: (CGSize) -> Bool = { $0.width >= PaeoniaSpacing.wideLayoutMinWidth }
    @ViewBuilder package var content: (Bool) -> Content

    package init(
        isWide: @escaping (CGSize) -> Bool = { $0.width >= PaeoniaSpacing.wideLayoutMinWidth },
        @ViewBuilder content: @escaping (Bool) -> Content
    ) {
        self.isWide = isWide
        self.content = content
    }

    package var body: some View {
        GeometryReader { proxy in
            content(isWide(proxy.size))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

nonisolated extension GeometryProxy {
    /// The width between the system's side margins (`.contentMargins(for: .container)`).
    package var widthInsideMargins: CGFloat {
        let margins = contentMargins(for: .container, edges: .horizontal)
        return size.width - margins.leading - margins.trailing
    }
}

/// Reports its content's own height to the row, then gives the content at least
/// `PaeoniaSpacing.compactButtonHeight`, centered on the same line.
private struct PaeoniaTapTargetLayout: Layout {
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil)) ?? .zero
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let height = max(bounds.height, PaeoniaSpacing.compactButtonHeight)
        subviews.first?.place(
            at: CGPoint(x: bounds.midX, y: bounds.midY),
            anchor: .center,
            proposal: ProposedViewSize(width: bounds.width, height: height)
        )
    }
}
