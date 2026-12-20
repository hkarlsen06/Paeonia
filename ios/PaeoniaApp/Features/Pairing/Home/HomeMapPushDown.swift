import SwiftUI

/// Measure the cards before giving the map the rest of the page. The tall checklist
/// makes the page longer in this same pass. Reporting its height through state would
/// first shrink the map and then grow it back.
struct HomeMapPageLayout: Layout {
    let fillHeight: CGFloat?
    let reservesRows: Bool

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 2 else { return .zero }
        let column = ProposedViewSize(width: proposal.width, height: nil)
        let header = subviews[0].sizeThatFits(column)
        let cards = subviews[1].dimensions(in: column)
        let height = header.height + cards.height
        return CGSize(
            width: max(header.width, cards.width),
            height: max(height, (fillHeight ?? 0) + pushDown(cards))
        )
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        let column = ProposedViewSize(width: bounds.width, height: nil)
        // Loading leaves spare space above the tiles. Once the real rows are
        // known, only the map gets the remaining height.
        let waiting = fillHeight != nil && reservesRows
        let mapHeight = waiting ? subviews[0].sizeThatFits(column).height
            : max(0, bounds.height - subviews[1].sizeThatFits(column).height)
        let cards = ProposedViewSize(width: bounds.width, height: waiting ? max(0, bounds.height - mapHeight) : nil)
        subviews[0].place(at: bounds.origin, proposal: ProposedViewSize(width: bounds.width, height: mapHeight))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + mapHeight), proposal: cards)
    }

    /// Both guides travel through the same stack, so their difference is just the
    /// part of the card that should extend the page, wherever the card sits.
    private func pushDown(_ cards: ViewDimensions) -> CGFloat {
        guard fillHeight != nil, let start = cards[explicit: .pushDownStart],
              let end = cards[explicit: .pushDownEnd] else { return 0 }
        return max(0, end - start)
    }
}

nonisolated private extension VerticalAlignment {
    enum PushDownStart: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
    }

    enum PushDownEnd: AlignmentID {
        static func defaultValue(in context: ViewDimensions) -> CGFloat { 0 }
    }

    static let pushDownStart = VerticalAlignment(PushDownStart.self)
    static let pushDownEnd = VerticalAlignment(PushDownEnd.self)
}

extension View {
    /// Only the first `creep` points of this card take space from the map.
    func homeMapPushesDown(creep: CGFloat = 72) -> some View {
        alignmentGuide(.pushDownStart) { _ in creep }
            .alignmentGuide(.pushDownEnd) { $0.height }
    }
}
