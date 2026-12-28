import SwiftUI

/// Lays out the map or the portraits, why there is no map, the cards and the tiles, from the
/// top. The page is at least as tall as the screen above the tab bar. With a map, the map gets
/// the room the others leave. Without one, the gaps above the portraits, above the cards and
/// above the tiles share it.
///
/// Measure the cards before sharing out the rest of the page. The tall checklist
/// makes the page longer in this same pass. Reporting its height through state would
/// first shrink the map and then grow it back.
struct HomeMapPageLayout: Layout {
    /// The gap between the bar and the portraits when there is no room to spare. It is part
    /// of the portraits' own height.
    static let portraitsGap = PaeoniaSpacing.space8
    private static let cardsGap = PaeoniaSpacing.space24
    private static let tilesGap = PaeoniaSpacing.space16
    /// Under the portraits' row, whose own height has the gap above it.
    static var smallestGaps: CGFloat { cardsGap + tilesGap }

    let fillHeight: CGFloat
    let hasMap: Bool
    /// The faces sit together in the middle of the open map (`HomeMapMetrics.facesEnd`), so the question
    /// moves up into the empty map under them. Nil while they are apart.
    var facesEnd: CGFloat?
    /// What the first card keeps clear above its content (`HomeMapMetrics.questionInset`).
    var cardsInset: CGFloat = 0

    private struct Rows {
        var topHeight: CGFloat
        let noticeHeight: CGFloat
        var cardsHeight: CGFloat
        var cardsGap: CGFloat = 0
        var tilesGap = HomeMapPageLayout.tilesGap
        let tilesHeight: CGFloat

        var cardsTop: CGFloat { topHeight + noticeHeight + cardsGap }
        var tilesTop: CGFloat { cardsTop + cardsHeight + tilesGap }
        var height: CGFloat { tilesTop + tilesHeight }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard subviews.count == 4 else { return .zero }
        let column = ProposedViewSize(width: proposal.width, height: nil)
        let width = subviews.map { $0.sizeThatFits(column).width }.max() ?? 0
        return CGSize(width: width, height: rows(subviews, in: column).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 4 else { return }
        let column = ProposedViewSize(width: bounds.width, height: nil)
        let rows = rows(subviews, in: column)
        func place(_ index: Int, at y: CGFloat, _ proposal: ProposedViewSize) {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: bounds.minY + y), proposal: proposal)
        }
        place(0, at: 0, ProposedViewSize(width: bounds.width, height: rows.topHeight))
        place(1, at: rows.topHeight, column)
        place(2, at: rows.cardsTop, ProposedViewSize(width: bounds.width, height: rows.cardsHeight))
        place(3, at: rows.tilesTop, column)
    }

    /// Even on a slow launch the question's placeholder sizes the page like the real card.
    private func rows(_ subviews: Subviews, in column: ProposedViewSize) -> Rows {
        let top = subviews[0].dimensions(in: column)
        let cards = subviews[2].dimensions(in: column)
        var rows = Rows(
            topHeight: top.height,
            noticeHeight: subviews[1].sizeThatFits(column).height,
            cardsHeight: cards.height,
            tilesHeight: subviews[3].sizeThatFits(column).height
        )
        if hasMap {
            // The cards start just under the map's last full row, and the map fades on behind them.
            rows.cardsGap = -HomeMapMetrics.cardsOverlap
            rows.topHeight += max(0, fillHeight + pushDown(cards) - rows.height)
            if let facesEnd {
                // The question takes the height as room under it, so the cards after it stay put.
                let framedBottom = rows.topHeight - HomeMapMetrics.fadeHeight
                let lift = HomeMapMetrics.questionLift(
                    framedBottom: framedBottom, facesEnd: facesEnd, inset: cardsInset
                )
                rows.cardsGap -= lift
                rows.cardsHeight += lift
            }
        } else {
            // The room the last pill's button keeps below it looks like part of the gap to the cards.
            let belowPills = rows.noticeHeight > 0 ? 0 : top.height - (top[explicit: .storyPillsBottom] ?? top.height)
            rows.tilesGap = 0
            let gaps = Self.evenGaps(
                atLeast: [Self.portraitsGap, Self.cardsGap + belowPills, Self.tilesGap],
                filling: fillHeight - rows.height + Self.portraitsGap + belowPills
            )
            rows.topHeight += gaps[0] - Self.portraitsGap
            rows.cardsGap = gaps[1] - belowPills
            rows.tilesGap = gaps[2]
        }
        return rows
    }

    /// Shares `height` out evenly. A gap that needs more than its share keeps what it needs, and
    /// the others share the rest.
    private static func evenGaps(atLeast minimums: [CGFloat], filling height: CGFloat) -> [CGFloat] {
        var rest = height
        var share: CGFloat = 0
        for (index, minimum) in minimums.sorted(by: >).enumerated() {
            share = rest / CGFloat(minimums.count - index)
            if minimum <= share { break }
            rest -= minimum
        }
        return minimums.map { max($0, share) }
    }

    /// Both guides travel through the same stack, so their difference is just the
    /// part of the card that should extend the page, wherever the card sits.
    private func pushDown(_ cards: ViewDimensions) -> CGFloat {
        guard let start = cards[explicit: .pushDownStart], let end = cards[explicit: .pushDownEnd] else { return 0 }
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
