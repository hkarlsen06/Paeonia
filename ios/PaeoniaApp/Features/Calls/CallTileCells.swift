import SwiftUI

/// How much of the screen a video has, which decides how round its pictures' corners are.
nonisolated enum CallTileRole: Equatable, Sendable {
    /// The video fills the screen alone.
    case fill
    /// Two videos share the screen, each with the part its shape takes (`line`).
    case split
    case preview
}

/// The one geometry that places a video's pictures in its tile, as the person sees the screen. The
/// call screen takes its pictures' places from it, and Picture in Picture and the photos will too, so
/// none of them can disagree about where a picture sits. Pictures of both cameras show whole in their
/// crop's shape (`CallCameraCrop`), never cropped to a place, with the stage's background around them.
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
    /// The corner of a picture that meets another across the gap, such as of two that share the
    /// screen, and the least any corner takes (`CallDisplayCorner.radii`). FaceTime's measure 31 pt
    /// (2026-11-30), the app's own card corner.
    static let splitRadius = PaeoniaRadius.standard
    /// The most of a line that pictures shown whole take beside one that fills, so the filling one
    /// keeps a strip, such as on an iPad held upright. A phone's 3:4 picture takes less (FaceTime's
    /// takes 61 percent).
    private static let wholeShare: CGFloat = 2 / 3
    /// The inset's longer side over the shorter side of the picture it sits on, and how far in from
    /// that picture's corner it sits, both measured on FaceTime (2026-11-30).
    private static let insetShare: CGFloat = 0.25
    private static let insetMargin = PaeoniaSpacing.space24
    private static let insetRadiusShare: CGFloat = 0.2

    /// Where the inset sits besides its corner: on a phone on its side where the call's top bar starts
    /// (`turnedTop`), and upright how far in the call's buttons start their row (`leadingAlignment`).
    struct InsetAnchor: Equatable, Sendable {
        var turnedTop: CGFloat?
        var leadingAlignment: CGFloat = 0
        /// While the controls hide, the inset sits in its picture's corner instead.
        var fallen: Fallen?
    }

    /// How the inset falls into its picture's corner while the controls hide (`CallHiddenCorners`).
    struct Fallen: Equatable, Sendable {
        let displayRadius: CGFloat
        /// The screen as the person sees it.
        let screen: CGRect
        /// A trailing inset starts under the photo button, which sits in that corner of the screen.
        let trailingTop: CGFloat
    }

    /// How far in from a picture's edge the controls in it sit, and the inset on its leading side: how far
    /// the picture reaches past the call's buttons, and at least a margin. One value, so they share a column.
    static func controlsInset(overhang: CGFloat) -> CGFloat {
        max(overhang, PaeoniaSpacing.space8)
    }

    /// Where each picture sits in `tile`. `fills` says which pictures take all the room the others leave,
    /// shown whole in it because their sender cut them to its shape (`CallStripShape`), and none do
    /// without it. The inset takes the top corner at `insetEdge` of the part of
    /// its picture inside `room`, such as clear of the call screen's top bar. On a phone on its side the
    /// call's top bar runs down the tile's outer edge, so the inset takes the corner away from it, level
    /// with the bar's first button and as far in from the tile's edge as the controls along its bottom.
    /// Upright its leading edge is the controls' (`controlsInset`). `ratio` is the width of a picture over its height.
    /// `bothMain` is the shape of the main picture of both cameras, which a closed picture's line sits at.
    func cells(
        in tile: CGRect, role: CallTileRole, insetEdge: HorizontalEdge, room: CGRect = .infinite,
        anchor: InsetAnchor = InsetAnchor(), bothMain: CGFloat = CallCameraCrop.main.aspectRatio(sideways: false),
        fills: (CallStageVideo) -> Bool = { _ in false }, ratio: (CallStageVideo) -> CGFloat
    ) -> [Cell] {
        let shownWhole = role == .preview ? CallVideoSource.previewRadius : Self.splitRadius
        switch self {
        case let .whole(video):
            let radius = role == .split
                ? Self.splitRadius : video.source.cornerRadius(isMain: role == .fill, width: tile.width)
            let cell = Cell(video: video, frame: tile, cornerRadius: radius)
            return [cell] + (closedSibling.map {
                [Self.closed($0, in: tile, cornerRadius: shownWhole, mainRatio: bothMain)]
            } ?? [])
        case let .split(main, other):
            // A preview is too small for a gap to leave a strip of the shape that was cut, so only the
            // pictures that share the screen fill, and a preview keeps both received shapes whole.
            let wants: [Want] = [.whole(ratio(main)), role != .preview && fills(other) ? .fill : .whole(ratio(other))]
            let frames = Self.line(wants, in: tile)
            return zip([main, other], frames).map { Cell(video: $0, frame: $1, cornerRadius: shownWhole) }
        case let .inset(main, inset):
            let size = CallStageLayout.fit(ratio(main), in: tile.size)
            let frame = CGRect(
                x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height)
            var small = Self.insetCell(
                inset, on: frame, clear: room, at: (insetEdge, anchor), ratio: ratio(inset))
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
        case let .split(main, other):
            let (before, after) = (ratio(main), ratio(other))
            return sideways ? before + after : 1 / (1 / before + 1 / after)
        }
    }

    /// What this video asks of its part of a screen that two videos share: its main picture whole
    /// while it shows two, and a lone camera all the room the other leaves, as the partner's does while
    /// this person sends both, when `fills` says so.
    func want(fills: (CallStageVideo) -> Bool, ratio: (CallStageVideo) -> CGFloat) -> Want {
        isWhole && fills(main) ? .fill : .whole(ratio(main))
    }

    /// The shape of the strip that the other of two pictures takes on a `screen` as the person sees it, next
    /// to a main picture of shape `mainRatio` (`line`). A screen too short to show both whole gets what `line`
    /// leaves.
    static func stripShape(onScreen screen: CGSize, mainRatio: CGFloat) -> CGFloat {
        guard screen.width > 0, screen.height > 0 else { return CallStripShape.fallback }
        let frames = line([.whole(mainRatio), .fill], in: CGRect(origin: .zero, size: screen))
        guard let strip = frames.last, strip.height > 0 else { return CallStripShape.fallback }
        return CallStripShape.sent(strip.width / strip.height)
    }

    /// `wants` one after the other along the longer side of `rect`, with a gap between, as FaceTime splits
    /// the screen. A picture shown whole spans the other side in its own shape, and `fill` takes what is
    /// left. Pictures shown whole that don't fit shrink together, and without a `fill` they sit together in
    /// the middle of the line.
    ///
    /// FaceTime's rule for what fills, from its screenshots of the partner's screen while the other phone
    /// sends both (2026-11-30), in pixels as seen:
    /// - Both upright, 921x2000: the main picture 921x1228 (0.750), whole at full width, a 20 gap, and the
    ///   other 921x752 (1.225) to the screen's top and bottom.
    /// - Viewer turned, sender upright, 2000x920: the main picture 685x920 (0.745), whole at full height, a 23
    ///   gap, and the other 920x920 (1.000). The room would have given it 1292x920 (1.40). The pair has equal
    ///   margins of 186 on its ends: (2000 - 685 - 23 - 920) / 2.
    /// - Both turned, 2000x920: the main picture 1236x920 (1.343), whole at full height, a 22 gap, and the
    ///   other 742x920 (0.807) to the screen's edge.
    /// One rule fits all three: the filling picture is never longer along the line than it is wide across it,
    /// so it is at most a square, and when the room would make it longer, the pair is centered with margins.
    /// Two pictures that start in the same orientation never reach it, so they fill the screen edge to edge.
    /// Only a turned viewer with an upright sender is measured to clamp. The mirror, an upright viewer with
    /// a turned sender, follows the same rule and no reference shows it.
    static func line(_ wants: [Want], in rect: CGRect) -> [CGRect] {
        // Picture in Picture lays its view out at no size before it grows, and a frame that isn't finite
        // makes UIKit throw.
        guard rect.width > 0, rect.height > 0 else {
            return wants.map { _ in CGRect(origin: CGPoint(x: rect.midX, y: rect.midY), size: .zero) }
        }
        let isColumn = rect.height >= rect.width
        let long = isColumn ? rect.height : rect.width
        let short = isColumn ? rect.width : rect.height
        let gaps = gap * CGFloat(wants.count - 1)
        let room = long - gaps
        let lengths = wants.map { want -> CGFloat? in
            guard case let .whole(ratio) = want else { return nil }
            return isColumn ? short / ratio : short * ratio
        }
        let whole = lengths.compactMap(\.self).reduce(0, +)
        let fills = lengths.filter { $0 == nil }.count
        let limit = fills > 0 ? room * wholeShare : room
        let scale = whole > limit ? limit / whole : 1
        let fillLength = fills > 0 ? min((room - whole * scale) / CGFloat(fills), short) : 0
        let used = whole * scale + fillLength * CGFloat(fills) + gaps
        var edge = (isColumn ? rect.minY : rect.minX) + (long - used) / 2
        return lengths.map { length in
            let along = length.map { $0 * scale } ?? fillLength
            let across = length == nil ? short : short * scale
            let start = (isColumn ? rect.minX : rect.minY) + (short - across) / 2
            var frame = isColumn
                ? CGRect(x: start, y: edge, width: across, height: along)
                : CGRect(x: edge, y: start, width: along, height: across)
            if length == nil {
                frame = Self.inStripRange(frame)
            }
            edge += along + gap
            return frame
        }
    }

    /// The room a filling picture gets, cut to the shapes a strip can be (`CallStripShape.allowed`), centered,
    /// so the shape the screen asks the other phone for is the shape it shows it in.
    private static func inStripRange(_ room: CGRect) -> CGRect {
        guard room.width > 0, room.height > 0 else { return room }
        let ratio = room.width / room.height
        let allowed = CallStripShape.allowed
        guard !allowed.contains(ratio) else { return room }
        let size = CallStageLayout.fit(min(max(ratio, allowed.lowerBound), allowed.upperBound), in: room.size)
        return CGRect(
            x: room.midX - size.width / 2, y: room.midY - size.height / 2, width: size.width, height: size.height)
    }

    /// The tile of a picture that is not showing: a line across `tile` where the two pictures of both
    /// cameras meet, where it waits to open, whichever of the two it becomes.
    private static func closed(
        _ video: CallStageVideo, in tile: CGRect, cornerRadius: CGFloat, mainRatio: CGFloat
    ) -> Cell {
        let frames = line([.whole(mainRatio), .fill], in: tile)
        let isColumn = tile.height >= tile.width
        let seam = isColumn
            ? CGRect(x: frames[1].minX, y: frames[1].minY - gap / 2, width: frames[1].width, height: 0)
            : CGRect(x: frames[1].minX - gap / 2, y: frames[1].minY, width: 0, height: frames[1].height)
        return Cell(video: video, frame: seam, cornerRadius: cornerRadius, isClosed: true)
    }

    private static func insetCell(
        _ video: CallStageVideo, on main: CGRect, clear room: CGRect,
        at place: (edge: HorizontalEdge, anchor: InsetAnchor), ratio: CGFloat
    ) -> Cell {
        let (edge, anchor) = place
        let side = min(main.width, main.height) * insetShare
        let size = CallStageLayout.fit(ratio, in: CGSize(width: side, height: side))
        if let fallen = anchor.fallen {
            let clear = main.intersection(room)
            let corner = clear.isNull || clear.isEmpty ? main : clear
            // The corner that is nearer the display's side. A picture that reaches both takes `edge`.
            let gapBefore = main.minX - fallen.screen.minX, gapAfter = fallen.screen.maxX - main.maxX
            let leads = abs(gapBefore - gapAfter) < 1 ? edge == .leading : gapBefore < gapAfter
            let frame = CGRect(
                x: leads ? corner.minX : corner.maxX - size.width,
                y: leads ? corner.minY : max(corner.minY, fallen.trailingTop),
                width: size.width, height: size.height)
            let radii = CallDisplayCorner.radii(
                of: frame, in: fallen.screen, display: fallen.displayRadius, small: size.width * insetRadiusShare)
            let radius = max(radii.topLeading, radii.topTrailing, radii.bottomLeading, radii.bottomTrailing)
            let rounded = min(radius, min(size.width, size.height) / 2)
            return Cell(video: video, frame: frame, cornerRadius: rounded, isInset: true)
        }
        if let turnedTop = anchor.turnedTop {
            let inset = PaeoniaSpacing.screenHorizontalPadding
            // Clear of the call's buttons, which a wide screen's picture reaches under.
            let x = edge == .leading
                ? max(main.minX, room.minX) + inset : min(main.maxX, room.maxX) - inset - size.width
            return Cell(
                video: video, frame: CGRect(x: x, y: max(main.minY, turnedTop), width: size.width, height: size.height),
                cornerRadius: size.width * insetRadiusShare, isInset: true)
        }
        let margin = min(insetMargin, side / 4)
        // Clear of what covers the picture's edge, while enough of it is clear to hold the inset.
        let clear = main.intersection(room)
        let corner = clear.width >= size.width + 2 * margin && clear.height >= size.height + 2 * margin ? clear : main
        let leading = main.minX + Self.controlsInset(overhang: max(0, room.minX - main.minX)) + anchor.leadingAlignment
        let x = edge == .leading ? leading : corner.maxX - margin - size.width
        return Cell(
            video: video, frame: CGRect(x: x, y: corner.minY + margin, width: size.width, height: size.height),
            cornerRadius: size.width * insetRadiusShare, isInset: true)
    }
}
