import SwiftUI

/// Where the call bubble and the partner's avatar sit: against the left or the right edge, at the
/// height the person dropped it, or along the top or the bottom, where it was dropped across the
/// screen. They share one spot, so the bubble shows where the avatar was.
nonisolated struct CallBubbleSpot: Equatable, Sendable {
    enum Height: Equatable, Sendable {
        /// Dropped as high or as low as it goes, it keeps to that end, so a keyboard or a panel that
        /// goes away later doesn't leave it in the middle of the screen.
        case top
        case bottom
        /// The center's height in the layer. The free area keeps it in.
        case center(CGFloat)
    }

    /// The side it sits against, or is nearest along the top or the bottom, and where it tucks away.
    var edge: HorizontalEdge
    var height: Height
    /// Horizontal center of a dock, or where dropped along the top or bottom. Nil keeps it against the edge.
    var x: CGFloat?

    static let initial = CallBubbleSpot(edge: .trailing, height: .top)

    var isLeading: Bool { edge == .leading }
}

/// The keyboard, chat panel and bottom controls are hard bounds, including after a drag.
nonisolated struct CallBubblePlacement {
    /// Room for a navigation bar under the status bar.
    private static let navigationBarClearance: CGFloat = 52
    static let margin = PaeoniaSpacing.space12
    /// How far ahead a throw reaches, in seconds of its speed when the finger lets go, when it picks
    /// the side and whether a fling tucks the bubble. The bubble itself rests where it was let go.
    private static let throwCarry: CGFloat = 0.1

    /// The layer's size.
    let size: CGSize
    /// Where a bubble's frame may go, in the layer's coordinates.
    private(set) var area: CGRect
    let layout: PartnerOverlayLayout

    /// Only the presence layer can occupy the space reserved for the face in a toolbar.
    /// Keep the normal top edge for calls.
    private(set) var toolbarAvatar: PartnerPosition?

    @MainActor
    func fittingToolbarAvatar(at edge: HorizontalEdge) -> Self {
        let slot = layout.slide < 1 ? layout.avatarSlot(at: edge) : layout.slidingToolbarAvatar
        guard let slot, slot == layout.partnerPicture || (slot.midX < area.midX) == (edge == .leading)
        else { return self }
        return fitting(slot)
    }

    /// With the avatar in `slot`, when that is a place in the row over the free area.
    func fitting(_ slot: CGRect?) -> Self {
        guard let slot, slot.minX >= 0, slot.maxX <= size.width, slot.midY >= 0, slot.maxY <= area.maxY,
              // On an iPad the camera's buttons start under the tab bar, inside the free area.
              slot.midY < area.minY || layout.hasButtons(below: CGPoint(x: slot.midX, y: slot.midY))
        else { return self }
        var result = self
        let height = PresenceAvatar.outerSize.height
        // The toolbar can sit closer to the window edge than a floating bubble.
        // Make room for the unscaled row, then draw it at the toolbar's size.
        let row = CGRect(x: slot.midX - height / 2, y: slot.midY - height / 2, width: height, height: height)
        result.area = area.union(row)
        result.toolbarAvatar = PartnerPosition(
            CGPoint(x: slot.midX, y: slot.midY), edge: slot.midX < area.midX ? .leading : .trailing,
            scale: min(1, min(slot.width, slot.height) / height))
        return result
    }

    init(size: CGSize, layout: PartnerOverlayLayout) {
        self.size = size
        self.layout = layout
        let margin = Self.margin
        // A sheet or cover lies over the card and the notice, not under them.
        let top = (layout.isCover ? 0 : layout.pageTop) + Self.navigationBarClearance
        let bottom = min(size.height, layout.controlsTop ?? size.height)
        area = CGRect(
            x: margin, y: top, width: max(0, size.width - 2 * margin), height: max(0, bottom - margin - top))
    }

    /// The center of a bubble of `bubble` size at `spot`, kept inside the free area. With no room
    /// left, such as above an open chat panel, it goes to the top.
    func center(of spot: CallBubbleSpot, bubble: CGSize) -> CGPoint {
        let leftmost = area.minX + bubble.width / 2
        let rightmost = max(leftmost, area.maxX - bubble.width / 2)
        let x = spot.x.map { min(max($0, leftmost), rightmost) } ?? (spot.isLeading ? leftmost : rightmost)
        let highest = area.minY + bubble.height / 2
        let lowest = max(area.minY, area.maxY - bubble.height) + bubble.height / 2
        let y: CGFloat = switch spot.height {
        case .top: highest
        case .bottom: lowest
        case let .center(y): min(max(y, highest), lowest)
        }
        return CGPoint(x: x, y: y)
    }

    /// In the top half something taller than the spot's row grows down from it, and in the bottom
    /// half up from it. A row with no room below it, as above an open chat panel, is at the top.
    func growsDownward(fromY y: CGFloat, rowHeight: CGFloat) -> Bool {
        y < area.midY || area.height < rowHeight
    }

    /// Where a dragged bubble settles.
    enum Landing: Equatable {
        case spot(CallBubbleSpot)
        /// Pushed over the left or right edge, or flung hard at it, which tucks the bubble or the
        /// partner's avatar away there. It comes back at the spot.
        case tucked(CallBubbleSpot)

        var spot: CallBubbleSpot {
            switch self {
            case let .spot(spot), let .tucked(spot): spot
            }
        }
    }

    /// Where a bubble that started at `spot` settles once the finger lets go: against the left or the
    /// right edge the throw heads for, at the height it was let go, or at the top, under the toolbar,
    /// or the bottom, where it was let go across the screen, when the throw heads nearer to that edge
    /// than to a side. The throw picks only the edge and whether a fling tucks it, so the bubble never
    /// slides on along the edge.
    func landing(from spot: CallBubbleSpot, translation: CGSize, velocity: CGSize, bubble: CGSize) -> Landing {
        let start = center(of: spot, bubble: bubble)
        let released = CGPoint(x: start.x + translation.width, y: start.y + translation.height)
        let carried = Self.carried(released, velocity: velocity)
        let edge: HorizontalEdge = carried.x < size.width / 2 ? .leading : .trailing
        var landed = CallBubbleSpot(edge: edge, height: settledHeight(released.y, bubble: bubble))
        if Self.tuck(released: released, carried: carried, bubble: bubble, width: size.width) != nil {
            return .tucked(landed)
        }
        if let end = nearerEnd(than: edge, to: carried, bubble: bubble) {
            landed.height = end
            landed.x = released.x
        }
        return .spot(landed)
    }

    /// Where a throw let go at `released` with `velocity` heads.
    static func carried(_ released: CGPoint, velocity: CGSize) -> CGPoint {
        CGPoint(x: released.x + velocity.width * throwCarry, y: released.y + velocity.height * throwCarry)
    }

    /// The side a window of `bubble` size, its middle let go at `released` and heading for `carried`, tucks away at
    /// on a screen `width` wide, or nil. A finger can't leave the screen, and it may hold the window anywhere, so a
    /// quarter of it over the edge, and at most 24 pt of it, is enough. A fling tucks only when it starts near that
    /// edge, so a throw across the screen never does.
    static func tuck(released: CGPoint, carried: CGPoint, bubble: CGSize, width: CGFloat) -> HorizontalEdge? {
        let edge: HorizontalEdge = carried.x < width / 2 ? .leading : .trailing
        let pastEdge = edge == .leading ? -released.x : released.x - width
        let overEdge = pastEdge + bubble.width / 2
        let startsNearEdge = pastEdge > -bubble.width * 1.5
        let flungPastEdge = edge == .leading ? -carried.x : carried.x - width
        return overEdge > min(bubble.width / 4, 24) || (startsNearEdge && flungPastEdge > bubble.width) ? edge : nil
    }

    /// The top or the bottom, if a bubble whose center heads for `point` is nearer to it than to the
    /// side `edge`. Each distance is how far the bubble would move to sit against that edge. The bottom
    /// is just above the bottom controls, such as the tab bar.
    private func nearerEnd(than edge: HorizontalEdge, to point: CGPoint, bubble: CGSize) -> CallBubbleSpot.Height? {
        let against = { center(of: CallBubbleSpot(edge: edge, height: $0), bubble: bubble) }
        // Each is below zero for a throw that heads past that edge.
        let toTop = point.y - against(.top).y
        let toBottom = against(.bottom).y - point.y
        let toSide = edge == .leading ? point.x - against(.top).x : against(.top).x - point.x
        guard min(toTop, toBottom) < toSide else { return nil }
        return toTop < toBottom ? .top : .bottom
    }

    /// Where a second window of `size` first shows beside the bubble, which is at `bubble` in the layer
    /// or, before it was ever laid out, at `spot`: right above it, else right below it, else against
    /// the other edge, so the two never start on top of each other.
    func spot(beside bubble: CGRect?, at spot: CallBubbleSpot, size: CGSize) -> CallBubbleSpot {
        let frame = bubble ?? {
            let unpinched = CGSize(width: 104, height: 148)
            let center = center(of: spot, bubble: unpinched)
            return CGRect(
                origin: CGPoint(x: center.x - unpinched.width / 2, y: center.y - unpinched.height / 2), size: unpinched)
        }()
        let gap = Self.margin
        if frame.minY - gap - size.height >= area.minY {
            return CallBubbleSpot(edge: spot.edge, height: .center(frame.minY - gap - size.height / 2))
        }
        if frame.maxY + gap + size.height <= area.maxY {
            return CallBubbleSpot(edge: spot.edge, height: .center(frame.maxY + gap + size.height / 2))
        }
        return CallBubbleSpot(edge: spot.isLeading ? .trailing : .leading, height: .center(frame.midY))
    }

    /// The height a bubble dropped with its center at `y` keeps.
    func settledHeight(_ y: CGFloat, bubble: CGSize) -> CallBubbleSpot.Height {
        let settled = center(of: CallBubbleSpot(edge: .trailing, height: .center(y)), bubble: bubble).y
        if settled >= center(of: CallBubbleSpot(edge: .trailing, height: .bottom), bubble: bubble).y { return .bottom }
        if settled <= area.minY + bubble.height / 2 { return .top }
        return .center(settled)
    }
}

extension View {
    /// Puts this view at `spot` with its row, a square of `rowHeight` such as the partner's face,
    /// at the spot and the row's end at `spot.edge`. A view wider than its row grows away from that
    /// end toward the middle of the screen, and moves in from the end only as far as it must to stay
    /// on screen. A view taller than its row grows away from the row toward the middle of the screen.
    func placed(at spot: CallBubbleSpot, rowHeight: CGFloat, in placement: CallBubblePlacement) -> some View {
        let row = placement.center(of: spot, bubble: CGSize(width: rowHeight, height: rowHeight))
        let downward = placement.growsDownward(fromY: row.y, rowHeight: rowHeight)
        // Size the card around a stationary face. Moving its center during the collapse
        // gives the glass and the photo different paths when the card changes sides.
        let anchor = CGPoint(x: placement.size.width / 2, y: placement.size.height / 2)
        let dx = row.x - anchor.x
        let dy = row.y - anchor.y
        let end = CGPoint(
            x: anchor.x + (spot.isLeading ? -rowHeight : rowHeight) / 2,
            y: anchor.y + (downward ? -rowHeight : rowHeight) / 2)
        return RowEndLayout(
            edge: spot.edge, rowEnd: end, downward: downward,
            area: placement.area.offsetBy(dx: -dx, dy: -dy)
        ) { self }
        .geometryGroup()
        .offset(x: dx, y: dy)
    }
}

/// Lays its one view out with its `edge` side at `rowEnd.x`, kept inside `area` across the screen,
/// and its top at `rowEnd.y` when it grows `downward`, else its bottom.
private struct RowEndLayout: Layout {
    let edge: HorizontalEdge
    let rowEnd: CGPoint
    let downward: Bool
    let area: CGRect

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        proposal.replacingUnspecifiedDimensions()
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard let view = subviews.first else { return }
        let size = view.sizeThatFits(ProposedViewSize(width: area.width, height: bounds.height))
        let x = edge == .leading ? rowEnd.x : rowEnd.x - size.width
        let minX = min(max(x, area.minX), area.maxX - size.width)
        let minY = downward ? rowEnd.y : rowEnd.y - size.height
        view.place(at: CGPoint(x: bounds.minX + minX, y: bounds.minY + minY), proposal: ProposedViewSize(size))
    }
}
