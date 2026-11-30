import SwiftUI

/// The Us tab on a wide iPad while its map can't draw: three columns about phone width, or two at accessibility
/// text sizes, so large text has room beside a card's buttons. The cards keep the
/// phone's order and fill in the way people read, left to right and then down. Each card
/// goes in the column that ends highest, and ties go left, so today's questions start at
/// the top left. Every card is one column wide, so no column is left with a gap.
struct HomeWideLayout: Layout {
    var columns = 3
    var spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width
        let height = frames(width: width, subviews: subviews).map(\.maxY).max() ?? 0
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(width: bounds.width, subviews: subviews)) {
            subview.place(
                at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                proposal: ProposedViewSize(frame.size)
            )
        }
    }

    private func frames(width: CGFloat, subviews: Subviews) -> [CGRect] {
        let columnWidth = (width - CGFloat(columns - 1) * spacing) / CGFloat(columns)
        var columnTops = [CGFloat](repeating: 0, count: columns)
        return subviews.map { subview in
            // `min(by:)` keeps the first of equal elements, so ties go left.
            let column = columnTops.indices.min { columnTops[$0] < columnTops[$1] } ?? 0
            let y = columnTops[column]
            let height = subview.sizeThatFits(ProposedViewSize(width: columnWidth, height: nil)).height
            columnTops[column] = y + height + spacing
            return CGRect(x: CGFloat(column) * (columnWidth + spacing), y: y, width: columnWidth, height: height)
        }
    }
}
