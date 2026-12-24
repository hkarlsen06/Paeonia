import SwiftUI

/// A vertical scroll view that leaves the rest of the space to the photo or chat behind it.
/// The same field or sheet stays mounted when the keyboard or larger type makes it scroll.
package struct PaeoniaFittingScroll<Content: View>: View {
    package var maxHeight: CGFloat = .infinity
    package var bounce: ScrollBounceBehavior = .basedOnSize
    @ViewBuilder package let content: Content

    package init(
        maxHeight: CGFloat = .infinity,
        bounce: ScrollBounceBehavior = .basedOnSize,
        @ViewBuilder content: () -> Content
    ) {
        self.maxHeight = maxHeight
        self.bounce = bounce
        self.content = content()
    }

    package var body: some View {
        FittingHeight(maxHeight: maxHeight) {
            ScrollView { content }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(bounce)
        }
    }

    private struct FittingHeight: Layout {
        let maxHeight: CGFloat

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let ideal = subviews.first?.sizeThatFits(.init(width: proposal.width, height: nil)) ?? .zero
            let height = min(ideal.height, proposal.height ?? maxHeight, maxHeight)
            return CGSize(width: ideal.width, height: max(0, height))
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            subviews.first?.place(at: bounds.origin, anchor: .topLeading, proposal: .init(bounds.size))
        }
    }
}
