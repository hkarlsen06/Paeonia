import SwiftUI

nonisolated extension CallOverlayChrome {
    /// The first piece of `part`.
    func rect(_ part: Part) -> CGRect? {
        pieces.first { $0.part == part }?.rect
    }

    /// How far a view laid out at its home moves to its piece, as the view is drawn: turned with the screen
    /// (`drawnTurned`), as in the turned top bar, or on the screen as it is.
    func shift(_ part: Part, drawnTurned: Bool = false) -> CGSize {
        guard let home = homes[part], let rect = rect(part) else { return .zero }
        let seenShift = CGPoint(x: rect.minX - home.minX, y: rect.minY - home.minY)
        let shift = drawnTurned ? seenShift : turn.onScreen(seenShift)
        return CGSize(width: shift.x, height: shift.y)
    }

    /// The line a picture resting on `edge` stops at: `clearance` from every piece of that edge whose span comes
    /// within `reach` of `span`, and with none, the edge's `base` inset. `span` runs along the edge. The tab of
    /// tucked previews marks where they come back, so it moves nothing.
    func rest(on edge: Edge, span: ClosedRange<CGFloat>) -> CGFloat {
        Self.rest(on: edge, span: span, pieces: pieces.filter { $0.part != .previewTab }, base: base, seen: seen)
    }

    /// `gap` is how far a piece of that part is kept from, `clearance` unless the one resting is a button.
    static func rest(
        on edge: Edge, span: ClosedRange<CGFloat>, pieces: [Piece], base: EdgeInsets, seen: CGSize,
        gap: (Part) -> CGFloat = { _ in clearance }
    ) -> CGFloat {
        let axis: Axis = edge == .top || edge == .bottom ? .horizontal : .vertical
        let under = pieces.filter { $0.edge == edge && near($0.rect, span, along: axis) }
        return switch edge {
        case .top: under.map { $0.rect.maxY + gap($0.part) }.reduce(base.top, max)
        case .bottom: under.map { $0.rect.minY - gap($0.part) }.reduce(seen.height - base.bottom, min)
        case .leading: under.map { $0.rect.maxX + gap($0.part) }.reduce(base.leading, max)
        case .trailing: under.map { $0.rect.minX - gap($0.part) }.reduce(seen.width - base.trailing, min)
        }
    }

    /// Where something of `size` sits in `corner`: resting on its top or bottom edge at its side's inset, then on its
    /// side at that height, and so on until neither moves it.
    func room(for corner: CallPreviewCorner, size: CGSize) -> CGRect {
        let leads = corner.horizontal == .leading
        func top(at x: CGFloat) -> CGFloat {
            let span = x...(x + size.width)
            return corner.vertical == .top ? rest(on: .top, span: span) : rest(on: .bottom, span: span) - size.height
        }
        var x = leads ? base.leading : seen.width - base.trailing - size.width
        var y = top(at: x)
        for _ in 0..<3 {
            let band = y...(y + size.height)
            let next = leads ? rest(on: .leading, span: band) : rest(on: .trailing, span: band) - size.width
            let below = top(at: next)
            if next == x, below == y { break }
            (x, y) = (next, below)
        }
        return CGRect(origin: CGPoint(x: x, y: y), size: size)
    }

    /// How tall a column at `span` across the screen can be, between what rests on the top and the bottom edges.
    func height(at span: ClosedRange<CGFloat>) -> CGFloat {
        max(0, rest(on: .bottom, span: span) - rest(on: .top, span: span))
    }

    /// Where previews may line up in the top bar's row as seen: between the title block and the top buttons, tops on
    /// the bar's top line. With the bar gone, along the top edge.
    var topRow: (span: ClosedRange<CGFloat>, top: CGFloat) {
        let title = rect(.title), buttons = rect(.topButtons)
        let start = title.map { $0.maxX + Self.clearance } ?? base.leading
        let end = buttons.map { $0.minX - Self.clearance } ?? seen.width - base.trailing
        let top = [title, buttons].compactMap { $0?.minY }.min() ?? base.top
        return (start...max(start, end), top)
    }

    /// The largest rect `clearance` from every piece and from `others`, inside `bounds` (the base insets' rect by
    /// default). With `ratio`, the one a picture of that shape shows largest in, and of those the largest, so the
    /// picture centers in all the room it has.
    func freeRoom(for ratio: CGFloat? = nil, besides others: [CGRect] = [], within bounds: CGRect? = nil) -> CGRect {
        let bounds = bounds ?? CGRect(
            x: base.leading, y: base.top, width: max(0, seen.width - base.leading - base.trailing),
            height: max(0, seen.height - base.top - base.bottom))
        let blocked = (pieces.map(\.rect) + others)
            .map { $0.insetBy(dx: -Self.clearance, dy: -Self.clearance) }
            .filter { $0.intersects(bounds) }
        let lines = Set([bounds.minY, bounds.maxY] + blocked.flatMap { [$0.minY, $0.maxY] })
            .filter { $0 >= bounds.minY && $0 <= bounds.maxY }.sorted()
        func score(_ rect: CGRect) -> CGFloat {
            let size = ratio.map { CallStageLayout.fit($0, in: rect.size) } ?? rect.size
            return size.width * size.height
        }
        func beats(_ rect: CGRect, _ other: CGRect) -> Bool {
            let (one, two) = (score(rect), score(other))
            return one > two + 0.5 || (one >= two - 0.5 && rect.width * rect.height > other.width * other.height)
        }
        var best = CGRect(x: bounds.midX, y: bounds.midY, width: 0, height: 0)
        for (index, top) in lines.enumerated() {
            for bottom in lines[(index + 1)...] {
                let across = blocked.filter { $0.minY < bottom && $0.maxY > top }
                    .map { ($0.minX, $0.maxX) }.sorted { $0.0 < $1.0 }
                var start = bounds.minX
                for (low, high) in across + [(bounds.maxX, bounds.maxX)] {
                    let end = min(low, bounds.maxX)
                    let rect = CGRect(x: start, y: top, width: end - start, height: bottom - top)
                    if rect.width > 0, beats(rect, best) { best = rect }
                    start = max(start, high)
                }
            }
        }
        return best
    }

    /// Something of `size` resting on the top or bottom `edge`, centered at `center` along it as far as the pieces on
    /// the sides let it.
    func rested(_ size: CGSize, on edge: Edge, center: CGFloat) -> CGRect {
        func top(at x: CGFloat) -> CGFloat {
            let span = x...(x + size.width)
            return edge == .top ? rest(on: .top, span: span) : rest(on: .bottom, span: span) - size.height
        }
        let low = base.leading, high = seen.width - base.trailing - size.width
        var x = min(max(center - size.width / 2, low), max(low, high))
        let band = top(at: x)...(top(at: x) + size.height)
        let (start, end) = (rest(on: .leading, span: band), rest(on: .trailing, span: band) - size.width)
        x = start <= end ? min(max(x, start), end) : (start + end) / 2
        return CGRect(origin: CGPoint(x: x, y: top(at: x)), size: size)
    }

    static func near(_ rect: CGRect, _ span: ClosedRange<CGFloat>, along axis: Axis) -> Bool {
        let (low, high) = axis == .horizontal ? (rect.minX, rect.maxX) : (rect.minY, rect.maxY)
        return low < span.upperBound + reach && span.lowerBound < high + reach
    }

    static func near(_ rect: CGRect, _ other: CGRect, along axis: Axis) -> Bool {
        near(rect, axis == .horizontal ? other.minX...other.maxX : other.minY...other.maxY, along: axis)
    }

    /// The shortest distance between two rects, zero where they touch or overlap.
    static func distance(_ one: CGRect, _ other: CGRect) -> CGFloat {
        let dx = max(other.minX - one.maxX, one.minX - other.maxX, 0)
        let dy = max(other.minY - one.maxY, one.minY - other.maxY, 0)
        return (dx * dx + dy * dy).squareRoot()
    }

    /// Each piece as `name x y width height`, after `turn <turn>` and `covers <name>` for each piece that covers
    /// the shared screen, separated by `;`, for scripts/call-frames.
    var marker: String {
        (["turn \(turn)"] + covering.map { "covers \($0.name)" } + pieces.map { piece in
            let rect = piece.rect
            return String(
                format: "%@ %.1f %.1f %.1f %.1f", piece.part.name, rect.minX, rect.minY, rect.width, rect.height)
        }).joined(separator: ";")
    }
}

private nonisolated extension CallOverlayChrome.Part {
    var name: String {
        switch self {
        case let .camera(control): "camera.\(control.rawValue)"
        case let .notice(index): "notice.\(index)"
        default: "\(self)"
        }
    }
}
