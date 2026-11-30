import SwiftUI

/// How much of the screen a video has, which decides how round its pictures' corners are.
nonisolated enum CallTileRole: Equatable, Sendable {
    /// The video fills the screen alone.
    case fill
    /// Two videos share the screen, half each.
    case half
    case preview
}

/// The one geometry that places a video's pictures in its tile, as the person sees the screen. The
/// call screen takes its pictures' places from it, and Picture in Picture and the photos will too, so
/// none of them can disagree about where a picture sits. Pictures of both cameras are squares that
/// show whole, never cropped to a place, with the stage's background around them.
nonisolated extension CallTileArrangement {
    struct Cell: Equatable, Sendable {
        let video: CallStageVideo
        /// Inside the tile.
        let frame: CGRect
        let cornerRadius: CGFloat
        /// A small picture over another, which stands out with an edge.
        var isInset = false
        /// A line across the tile with no picture to show yet, where a camera that is not sending
        /// waits to open.
        var isClosed = false
        /// The widths of the small and the large picture of two that trade places, which each picture
        /// passes through as it moves to the other's place.
        var trade: ClosedRange<CGFloat>?
    }

    /// What a picture asks of its place along a line of them.
    enum Want: Equatable, Sendable {
        /// Its own shape, shown whole.
        case whole(CGFloat)
        /// All the room the others leave.
        case fill
    }

    static let gap = CallStageLayout.previewGap
    /// The corner of a picture that shows whole at full size, such as a half of the screen.
    static let halfRadius = PaeoniaRadius.radius28
    /// The inset's side over the shorter side of the picture it sits on.
    private static let insetShare: CGFloat = 0.25
    private static let insetRadiusShare: CGFloat = 0.2

    /// Where each picture sits in `tile`. The inset takes the top corner at `insetEdge`. `ratio` is the
    /// width of a picture over its height.
    func cells(
        in tile: CGRect, role: CallTileRole, insetEdge: HorizontalEdge, ratio: (CallStageVideo) -> CGFloat
    ) -> [Cell] {
        let shownWhole = role == .preview ? CallVideoSource.previewRadius : Self.halfRadius
        switch self {
        case let .whole(video):
            let radius = role == .half
                ? Self.halfRadius : video.source.cornerRadius(isMain: role == .fill, width: tile.width)
            let cell = Cell(video: video, frame: tile, cornerRadius: radius)
            return [cell] + (closedSibling.map { [Self.closed($0, in: tile, cornerRadius: shownWhole)] } ?? [])
        case let .halves(first, second):
            let frames = Self.line([.whole(ratio(first)), .whole(ratio(second))], in: tile)
            return zip([first, second], frames).map { Cell(video: $0, frame: $1, cornerRadius: shownWhole) }
        case let .inset(main, inset):
            let size = CallStageLayout.fit(ratio(main), in: tile.size)
            let frame = CGRect(
                x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height)
            var small = Self.insetCell(inset, on: frame, edge: insetEdge, ratio: ratio(inset))
            let trade = small.frame.width...max(small.frame.width, frame.width)
            small.trade = trade
            return [Cell(video: main, frame: frame, cornerRadius: shownWhole, trade: trade), small]
        }
    }

    /// The shape of this video as a preview. Two pictures show one after the other, which is a tall
    /// shape while the phone is upright and a wide one while it is on its side.
    func previewAspectRatio(sideways: Bool, ratio: (CallStageVideo) -> CGFloat) -> CGFloat {
        switch self {
        case let .whole(video), let .inset(video, _):
            return ratio(video)
        case let .halves(first, second):
            let (before, after) = (ratio(first), ratio(second))
            return sideways ? before + after : 1 / (1 / before + 1 / after)
        }
    }

    /// What this video asks of its half of a screen that two videos share: its main picture whole
    /// while it shows two, otherwise all the room the other leaves.
    func want(ratio: (CallStageVideo) -> CGFloat) -> Want {
        if case let .inset(main, _) = self { .whole(ratio(main)) } else { .fill }
    }

    /// `wants` one after the other along the longer side of `rect`, with a gap between. A picture
    /// shown whole takes at most its share of the line, in the middle of the other side, and `fill`
    /// takes what is left. Without a `fill` they sit together in the middle of the line.
    static func line(_ wants: [Want], in rect: CGRect) -> [CGRect] {
        let isColumn = rect.height >= rect.width
        let long = isColumn ? rect.height : rect.width
        let short = isColumn ? rect.width : rect.height
        let share = (long - gap * CGFloat(wants.count - 1)) / CGFloat(wants.count)
        let box = isColumn ? CGSize(width: short, height: share) : CGSize(width: share, height: short)
        let fitted = wants.map { want -> CGSize? in
            if case let .whole(ratio) = want { CallStageLayout.fit(ratio, in: box) } else { nil }
        }
        func along(_ size: CGSize) -> CGFloat { isColumn ? size.height : size.width }
        let taken = fitted.compactMap { $0 }.reduce(gap * CGFloat(wants.count - 1)) { $0 + along($1) }
        let fills = fitted.filter { $0 == nil }.count
        let fillLength = fills > 0 ? (long - taken) / CGFloat(fills) : 0
        var edge = (isColumn ? rect.minY : rect.minX) + (long - (fills > 0 ? long : taken)) / 2
        return fitted.map { size in
            let length = size.map(along) ?? fillLength
            let across = size.map { isColumn ? $0.width : $0.height } ?? short
            let start = (isColumn ? rect.minX : rect.minY) + (short - across) / 2
            let frame = isColumn
                ? CGRect(x: start, y: edge, width: across, height: length)
                : CGRect(x: edge, y: start, width: length, height: across)
            edge += length + gap
            return frame
        }
    }

    /// The tile of a picture that is not showing, a line across the middle of `tile` along its longer
    /// side, which is where the halves meet.
    private static func closed(_ video: CallStageVideo, in tile: CGRect, cornerRadius: CGFloat) -> Cell {
        let isColumn = tile.height >= tile.width
        let line = isColumn
            ? CGRect(x: tile.minX, y: tile.midY, width: tile.width, height: 0)
            : CGRect(x: tile.midX, y: tile.minY, width: 0, height: tile.height)
        return Cell(video: video, frame: line, cornerRadius: cornerRadius, isClosed: true)
    }

    private static func insetCell(
        _ video: CallStageVideo, on main: CGRect, edge: HorizontalEdge, ratio: CGFloat
    ) -> Cell {
        let side = min(main.width, main.height) * insetShare
        let size = CallStageLayout.fit(ratio, in: CGSize(width: side, height: side))
        let margin = min(PaeoniaSpacing.space8, side / 4)
        let x = edge == .leading ? main.minX + margin : main.maxX - margin - size.width
        return Cell(
            video: video, frame: CGRect(x: x, y: main.minY + margin, width: size.width, height: size.height),
            cornerRadius: size.width * insetRadiusShare, isInset: true)
    }
}
