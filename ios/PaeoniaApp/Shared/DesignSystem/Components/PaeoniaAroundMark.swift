import SwiftUI

/// Words and a button around a mark that stands in the middle of the whole window, safe areas included, and never
/// moves. The two stand together at the bottom, under the mark. Where they don't fit there, in a low window or with
/// very large text, the words go over the mark, and a part that still doesn't fit scrolls in its own half.
///
/// The places follow from the window and the words alone. To show or hide a part, change its opacity and keep it
/// here, so nothing else moves.
package struct PaeoniaAroundMark<Words: View, Action: View>: View {
    /// From the middle of the mark to where the rest may start.
    private let clearance: CGFloat
    private let words: Words
    private let action: Action

    package init(clearance: CGFloat, @ViewBuilder words: () -> Words, @ViewBuilder action: () -> Action) {
        self.clearance = clearance
        self.words = words()
        self.action = action()
    }

    package var body: some View {
        GeometryReader { window in
            AroundMarkLayout(
                clearance: clearance, insets: window.safeAreaInsets,
                // Read here, because container margins come after the layout has measured how the words wrap.
                margins: window.contentMargins(for: .container, edges: .horizontal)
            ) {
                fitting(words)
                fitting(action)
            }
        }
        // The keyboard of the screen underneath would lift them.
        .ignoresSafeArea(.keyboard)
    }

    private func fitting(_ part: some View) -> some View {
        let column = part.frame(maxWidth: .infinity)
        return ViewThatFits(in: .vertical) {
            column
            ScrollView { column }.scrollIndicators(.hidden)
        }
    }
}

private struct AroundMarkLayout: Layout {
    let clearance: CGFloat
    let insets: EdgeInsets
    let margins: EdgeInsets

    func sizeThatFits(proposal: ProposedViewSize, subviews _: Subviews, cache _: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let start = bounds.minX + margins.leading
        let end = max(start, bounds.maxX - margins.trailing)
        let width = min(end - start, PaeoniaSpacing.focusedContentWidth)
        // A Duo has its clock on one side, so neither its safe area nor its margins are centered on the mark. The
        // column is, as far as the margins let it.
        let center = bounds.midX + (insets.trailing - insets.leading) / 2
        let x = min(max(center, start + width / 2), end - width / 2)
        func place(_ part: LayoutSubview, height: CGFloat, bottom: CGFloat) {
            part.place(
                at: CGPoint(x: x, y: bottom), anchor: .bottom,
                proposal: ProposedViewSize(width: width, height: height))
        }

        let middle = (bounds.minY - insets.top + bounds.maxY + insets.bottom) / 2
        let over = max(0, middle - clearance - bounds.minY)
        let bottom = bounds.maxY - PaeoniaSpacing.space24
        let under = max(0, bottom - middle - clearance)

        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }
        let button = min(heights[1], under)
        place(subviews[1], height: button, bottom: bottom)

        if heights[0] + PaeoniaSpacing.space16 + button <= under {
            place(subviews[0], height: heights[0], bottom: bottom - button - PaeoniaSpacing.space16)
        } else {
            let words = min(heights[0], over)
            place(subviews[0], height: words, bottom: bounds.minY + (over + words) / 2)
        }
    }
}
