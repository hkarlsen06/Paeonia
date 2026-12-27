import SwiftUI

// Build a page at a time. Most pages can lay out all the rows at once. Photo
// and drawing timelines keep loading media lazily and restore a row by ID.

extension View {
    /// Stay at the same point on the page when text wraps or the grid
    /// changes column count. A short page still opens at the top.
    package func keepsReadingPosition(hasMore: Bool = false) -> some View {
        modifier(ReadingPosition(hasMore: hasMore))
    }

    /// A lazy stack estimates its total height. Remember an actual row as
    /// well, so the estimate can change without losing the current entry.
    package func keepsReadingRow(initial: UUID? = nil, last: UUID?, hasMore: Bool) -> some View {
        modifier(ReadingRow(initial: initial, last: last, hasMore: hasMore))
    }

    /// Build another page of rows that are already on the phone.
    package func onScrollNearEnd(showMore limit: Binding<PaeoniaPageLimit>, of total: Int) -> some View {
        onScrollNearEnd(hasMore: limit.wrappedValue.count < total) {
            limit.wrappedValue.showMore(of: total)
        }
    }

    /// Load the next page within a screen of the end, and again each time
    /// the content grows while it stays that close.
    package func onScrollNearEnd(hasMore: Bool, _ action: @escaping () -> Void) -> some View {
        keepsReadingPosition(hasMore: hasMore)
            .onScrollGeometryChange(for: CGFloat?.self) { geometry in
                let remaining = geometry.contentSize.height - geometry.visibleRect.maxY
                return remaining < geometry.containerSize.height ? geometry.contentSize.height : nil
            } action: { _, nearEndHeight in
                if hasMore, nearEndHeight != nil { action() }
            }
    }
}

nonisolated extension ScrollGeometry {
    /// The fraction of the page already scrolled. The container already
    /// excludes the insets, while the visible rect reaches under the bars.
    package var readingAnchor: UnitPoint? {
        let offset = contentOffset.y + contentInsets.top
        let travel = contentSize.height - containerSize.height
        guard offset > 1, travel > 1 else { return nil }
        return offset >= travel - 1 ? .bottom : UnitPoint(x: 0.5, y: offset / travel)
    }
}

private struct ReadingPosition: ViewModifier {
    let hasMore: Bool
    @State private var anchor: UnitPoint?

    func body(content: Content) -> some View {
        content
            .defaultScrollAnchor(hasMore ? nil : anchor, for: .sizeChanges)
            .onScrollPhaseChange { _, phase, context in
                // Appending the next page must leave the current one in place.
                if phase == .idle { anchor = hasMore ? nil : context.geometry.readingAnchor }
            }
    }
}

private struct ReadingRow: ViewModifier {
    let initial: UUID?
    let last: UUID?
    let hasMore: Bool
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var position = ScrollPosition(idType: UUID.self)
    @State private var place: Place?

    private enum Place {
        case row(UUID)
        case end
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position, anchor: .top)
            .onScrollPhaseChange { _, phase, context in
                // Save on release. Shorter rows can briefly put the end
                // of the list here while text is resizing.
                guard phase == .idle else { return }
                switch context.geometry.readingAnchor {
                case nil: place = nil
                case .bottom where !hasMore: place = .end
                default: place = position.viewID(type: UUID.self).map(Place.row)
                }
            }
            .onChange(of: dynamicTypeSize) { restorePlace() }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { old, new in
                // On a fold the same photo can grow taller than the new viewport.
                if old > 0, new > 0 { restorePlace() }
            }
            .task {
                guard let initial else { return }
                await Task.yield()
                guard !Task.isCancelled else { return }
                // The first idle event belongs to the top of the new list.
                place = .row(initial)
                restorePlace()
            }
    }

    private func restorePlace() {
        switch place {
        case let .row(id): position.scrollTo(id: id, anchor: .top)
        case .end:
            // The edge alone can leave a lazy stack against the side of
            // a wider window. Aim for the center of the last card too.
            if let last {
                position.scrollTo(id: last, anchor: .bottom)
            } else {
                position.scrollTo(edge: .bottom)
            }
        case nil: break
        }
    }
}

/// How many rows of a list that is already on the phone to build, a page at a time.
package struct PaeoniaPageLimit {
    package static let pageSize = 25

    package private(set) var count = Self.pageSize

    package init() {
    }

    /// Adds a page while more of `total` waits.
    package mutating func showMore(of total: Int) {
        if total > count { count += Self.pageSize }
    }
}

/// An adaptive grid that measures every cell, in place of an adaptive `LazyVGrid`. It fits as
/// many equal columns of at least `minimumColumnWidth` as the width allows. Each row is as tall as
/// its tallest cell, and cells sit at the top of their row. With `fillsRows` a cell that can grow
/// is as tall as its row.
package struct PaeoniaAdaptiveGrid: Layout {
    package struct Cache {
        package var width: CGFloat?
        var subviewCount = 0
        var rowHeights: [CGFloat] = []

        package init(width: CGFloat? = nil, subviewCount: Int = 0, rowHeights: [CGFloat] = []) {
            self.width = width
            self.subviewCount = subviewCount
            self.rowHeights = rowHeights
        }
    }

    package var minimumColumnWidth: CGFloat
    package var columnSpacing: CGFloat
    package var rowSpacing: CGFloat
    package var fillsRows: Bool

    package init(
        minimumColumnWidth: CGFloat, columnSpacing: CGFloat, rowSpacing: CGFloat, fillsRows: Bool = false
    ) {
        self.minimumColumnWidth = minimumColumnWidth
        self.columnSpacing = columnSpacing
        self.rowSpacing = rowSpacing
        self.fillsRows = fillsRows
    }

    package func makeCache(subviews: Subviews) -> Cache {
        Cache()
    }

    package func updateCache(_ cache: inout Cache, subviews: Subviews) {
        cache.width = nil
        cache.subviewCount = 0
        cache.rowHeights.removeAll(keepingCapacity: true)
    }

    package func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        // SwiftUI can probe with an unbounded proposal before it knows the
        // window width. A column count needs a finite width even for that probe.
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? minimumColumnWidth
        let heights = cachedRowHeights(width: width, subviews: subviews, cache: &cache)
        let spacing = rowSpacing * CGFloat(max(heights.count - 1, 0))
        return CGSize(width: width, height: heights.reduce(0, +) + spacing)
    }

    package func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        let columns = columnCount(width: bounds.width)
        let cellWidth = columnWidth(width: bounds.width, columns: columns)
        var y = bounds.minY
        for (row, height) in cachedRowHeights(width: bounds.width, subviews: subviews, cache: &cache).enumerated() {
            for column in 0..<columns {
                let index = row * columns + column
                guard index < subviews.count else { break }
                subviews[index].place(
                    at: CGPoint(x: bounds.minX + CGFloat(column) * (cellWidth + columnSpacing), y: y),
                    proposal: ProposedViewSize(width: cellWidth, height: fillsRows ? height : nil)
                )
            }
            y += height + rowSpacing
        }
    }

    private func cachedRowHeights(width: CGFloat, subviews: Subviews, cache: inout Cache) -> [CGFloat] {
        if cache.width == width, cache.subviewCount == subviews.count {
            return cache.rowHeights
        }
        let heights = rowHeights(width: width, subviews: subviews)
        cache.width = width
        cache.subviewCount = subviews.count
        cache.rowHeights = heights
        return heights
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
