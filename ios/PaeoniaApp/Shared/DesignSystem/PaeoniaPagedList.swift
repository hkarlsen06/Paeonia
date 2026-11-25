import SwiftUI

// A long list in a scroll view builds its rows up front, a page at a time, instead of in a lazy
// stack or grid. A lazy container guesses the height of rows it has not built and corrects the
// guess as each one comes on screen, and with rows of different heights the scroll hitches on the
// way down. Rows of one fixed height can stay lazy, because the guess is then right.

extension View {
    /// Calls `action` once the end of the scroll content is within a screen, and again each time
    /// the content grows while it stays that close, so the next page is built or fetched before
    /// the person reaches it. Put it on the scroll view.
    func onScrollNearEnd(_ action: @escaping () -> Void) -> some View {
        onScrollGeometryChange(for: CGFloat?.self) { geometry in
            let isNearEnd = geometry.visibleRect.maxY > geometry.contentSize.height - geometry.containerSize.height
            return isNearEnd ? geometry.contentSize.height : nil
        } action: { _, nearEndHeight in
            if nearEndHeight != nil { action() }
        }
    }
}

/// How many rows of a list that is already on the phone to build, a page at a time.
struct PaeoniaPageLimit {
    static let pageSize = 25

    private(set) var count = Self.pageSize

    /// Adds a page while more of `total` waits.
    mutating func showMore(of total: Int) {
        if total > count { count += Self.pageSize }
    }
}

/// An adaptive grid that measures every cell, in place of an adaptive `LazyVGrid`. It fits as
/// many equal columns of at least `minimumColumnWidth` as the width allows. Each row is as tall as
/// its tallest cell, and cells sit at the top of their row.
struct PaeoniaAdaptiveGrid: Layout {
    var minimumColumnWidth: CGFloat
    var columnSpacing: CGFloat
    var rowSpacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? minimumColumnWidth
        let heights = rowHeights(width: width, subviews: subviews)
        let spacing = rowSpacing * CGFloat(max(heights.count - 1, 0))
        return CGSize(width: width, height: heights.reduce(0, +) + spacing)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let columns = columnCount(width: bounds.width)
        let cellWidth = columnWidth(width: bounds.width, columns: columns)
        var y = bounds.minY
        for (row, height) in rowHeights(width: bounds.width, subviews: subviews).enumerated() {
            for column in 0..<columns {
                let index = row * columns + column
                guard index < subviews.count else { break }
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (cellWidth + columnSpacing), y: y),
                    proposal: ProposedViewSize(width: cellWidth, height: nil)
                )
            }
            y += height + rowSpacing
        }
    }

    private func columnCount(width: CGFloat) -> Int {
        max(1, Int((width + columnSpacing) / (minimumColumnWidth + columnSpacing)))
    }

    private func columnWidth(width: CGFloat, columns: Int) -> CGFloat {
        (width - columnSpacing * CGFloat(columns - 1)) / CGFloat(columns)
    }

    private func rowHeights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        let columns = columnCount(width: width)
        let cell = ProposedViewSize(width: columnWidth(width: width, columns: columns), height: nil)
        return stride(from: 0, to: subviews.count, by: columns).map { start in
            subviews[start..<min(start + columns, subviews.count)].map { $0.sizeThatFits(cell).height }.max() ?? 0
        }
    }
}
