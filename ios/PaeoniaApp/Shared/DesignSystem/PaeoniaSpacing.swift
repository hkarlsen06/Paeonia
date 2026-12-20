import SwiftUI

nonisolated enum PaeoniaSpacing {
    static let space2: CGFloat = 2
    static let space4: CGFloat = 4
    static let space8: CGFloat = 8
    static let space12: CGFloat = 12
    static let space16: CGFloat = 16
    static let space20: CGFloat = 20
    static let space24: CGFloat = 24
    static let space32: CGFloat = 32
    static let space40: CGFloat = 40

    static let screenTopSpacing: CGFloat = 24
    static let sectionSpacing: CGFloat = 24
    static let cardContentPadding: CGFloat = 16
    static let buttonHeight: CGFloat = 52
    /// Minimum compact control height. Keep this at the platform's 44-point
    /// touch-target floor even when the visual treatment is intentionally quiet.
    static let compactButtonHeight: CGFloat = 44

    /// Bottom inset for the small caption labels overlaid at the bottom of the Home
    /// tiles (the map distance and the widget CTA). Tuned to sit on the Apple
    /// Maps watermark line so the two tiles read consistently. Adjust this single
    /// value to nudge both labels together.
    static let tileCaptionBottomInset: CGFloat = 10

    /// Widest a screen's content column grows. On iPhone the screen is narrower,
    /// so this only matters on iPad, where a phone layout stretched edge to edge
    /// reads badly. A centered column sits clear of the system's side margins, so
    /// `.contentMargins(for: .container)` inside it adds nothing.
    static let readableContentWidth: CGFloat = 680
    /// Narrower column for the welcome, sign-in, onboarding, paywall, and pairing
    /// screens, where a short stack of copy and buttons should stay phone-sized.
    static let focusedContentWidth: CGFloat = 430
    /// Narrowest window that gets the wide layout. Every iPad is at least this
    /// wide in landscape and narrower in portrait, so portrait and split-screen
    /// iPads keep the single column, and so does every iPhone, an unfolded
    /// iPhone Duo (951 points) included.
    static let wideLayoutMinWidth: CGFloat = 1_100
    /// Widest the content grows in the wide iPad layout.
    static let wideContentWidth: CGFloat = 1_240
}

extension View {
    /// Caps the content at `PaeoniaSpacing.readableContentWidth` and centers it in
    /// the space it was given. Put it on the content inside a scroll view, not on the
    /// scroll view, so the background and scroll edge still reach the screen edges.
    ///
    /// The content keeps its top edge. A lazy stack inside can report a height for a frame
    /// that differs from the one it lays out at, and a centered frame then moved the whole
    /// scrolling list by half the difference for a frame.
    func paeoniaReadableWidth(
        _ maxWidth: CGFloat = PaeoniaSpacing.readableContentWidth,
        alignment: HorizontalAlignment = .center
    ) -> some View {
        frame(maxWidth: maxWidth, alignment: Alignment(horizontal: alignment, vertical: .top))
            .frame(maxWidth: .infinity, alignment: .top)
    }

    /// A tap target at least 44 points tall for a button label in a compact row. The row
    /// lays out at the label's own height, and the hit area and VoiceOver frame reach into
    /// the padding above and below it. Put it on a button's label.
    func paeoniaTapTarget() -> some View {
        PaeoniaTapTargetLayout {
            frame(maxHeight: .infinity)
                .contentShape(Rectangle())
        }
    }

    /// Sets `isWide` while this view is at least `PaeoniaSpacing.wideLayoutMinWidth`
    /// wide, which in practice means an iPad in landscape. Put it on a view that
    /// fills the screen width, such as the scroll view.
    func paeoniaWideLayout(_ isWide: Binding<Bool>) -> some View {
        onGeometryChange(for: Bool.self) { proxy in
            proxy.size.width >= PaeoniaSpacing.wideLayoutMinWidth
        } action: { newValue in
            isWide.wrappedValue = newValue
        }
    }
}

/// Choose a full-width screen's columns in its first layout pass. A width reported
/// through state draws the phone layout first on a landscape iPad.
struct PaeoniaWindowLayout<Content: View>: View {
    @ViewBuilder var content: (Bool) -> Content

    var body: some View {
        GeometryReader { proxy in
            content(proxy.size.width >= PaeoniaSpacing.wideLayoutMinWidth)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

nonisolated extension GeometryProxy {
    /// The width between the system's side margins (`.contentMargins(for: .container)`).
    var widthInsideMargins: CGFloat {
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
