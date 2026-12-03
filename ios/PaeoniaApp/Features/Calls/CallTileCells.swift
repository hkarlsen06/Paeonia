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
/// call screen, Picture in Picture and the photos take their pictures' places from it, so none of them
/// can disagree about where a picture sits. Pictures of both cameras show in their crop's shape
/// (`CallCameraCrop`), never cropped further to a place, with the stage's background around them.
nonisolated extension CallTileArrangement {
    struct Cell: Equatable, Sendable {
        let video: CallStageVideo
        /// Inside the tile.
        let frame: CGRect
        let cornerRadius: CGFloat
        /// A small picture over another, which stands out with an edge.
        var isInset = false
        /// The widths of the small and the large picture of two that trade places, which each picture
        /// passes through as it moves to the other's place.
        var trade: ClosedRange<CGFloat>?
    }

    /// What a picture asks of its place along a line of them.
    enum Want: Equatable, Sendable {
        /// Its own shape, shown whole.
        case whole(CGFloat)
        /// All the room the others leave, up to a square (`line`).
        case fill
        /// All the room the others leave, in any shape a strip can be, for the partner's camera that crops at
        /// capture to the shape this screen asks for (`CallCameraSending.anyShape`).
        case room

        /// `fill`, or `room` for a picture that takes any shape.
        static func filling(anyShape: Bool) -> Self {
            anyShape ? .room : .fill
        }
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

    /// How the inset falls into its picture's corner while the controls hide.
    struct Fallen: Equatable, Sendable {
        let displayRadius: CGFloat
        /// The screen as the person sees it.
        let screen: CGRect
        /// What stays, which the inset rests clear of on its top or bottom edge (`CallOverlayChrome.rest`).
        let chrome: CallOverlayChrome
    }

    /// How far in from a picture's edge the controls in it sit, and the inset on its leading side: how far
    /// the picture reaches past the call's buttons, and at least a margin. One value, so they share a column.
    static func controlsInset(overhang: CGFloat) -> CGFloat {
        max(overhang, PaeoniaSpacing.space8)
    }

    /// Where each picture sits in `tile`. With `stripsFill`, a picture in the strip takes all the room the others
    /// leave, which is the shape this screen asks the other phone for (`CallStripShape`). Without it, such as on
    /// a photo's canvas, which is not the screen, it keeps its crop's shape. The inset takes the corner at
    /// `insetEdge` and `insetVertical` of the part of its picture inside `room`, such as clear of the call
    /// screen's top bar. On a phone on its side a top inset sits level
    /// with the top bar's first button. Upright a leading inset's edge is the controls' (`controlsInset`).
    /// `ratio` is the width of a picture over its height, and `anyShape` says which picture takes any shape
    /// (`Want.room`).
    func cells(
        in tile: CGRect, role: CallTileRole, insetEdge: HorizontalEdge, insetVertical: VerticalEdge = .top,
        room: CGRect = .infinite,
        anchor: InsetAnchor = InsetAnchor(), stripsFill: Bool = false,
        anyShape: (CallStageVideo) -> Bool = { _ in false },
        ratio: (CallStageVideo) -> CGFloat
    ) -> [Cell] {
        let shownWhole = role == .preview ? CallVideoSource.previewRadius : Self.splitRadius
        switch self {
        case let .whole(video):
            let radius = role == .split
                ? Self.splitRadius : video.source.cornerRadius(isMain: role == .fill, width: tile.width)
            return [Cell(video: video, frame: tile, cornerRadius: radius)]
        case let .split(main, other):
            // A preview is too small for a gap to leave a strip of the shape that was asked for, so only the
            // pictures that share the screen fill, and a preview keeps both crops' shapes.
            let wants: [Want] = [
                .whole(ratio(main)),
                role != .preview && stripsFill ? .filling(anyShape: anyShape(other)) : .whole(ratio(other)),
            ]
            let frames = Self.line(wants, in: tile)
            return zip([main, other], frames).map { Cell(video: $0, frame: $1, cornerRadius: shownWhole) }
        case let .inset(main, _) where role == .preview:
            // A preview shows the main camera alone, as FaceTime's own preview shows one picture: an inset there
            // was 27 by 22 pt, too small to see, and one large enough to see covered half the preview.
            return [Cell(video: main, frame: tile, cornerRadius: shownWhole)]
        case let .inset(main, inset):
            let size = CallStageLayout.fit(ratio(main), in: tile.size)
            let frame = CGRect(
                x: tile.midX - size.width / 2, y: tile.midY - size.height / 2, width: size.width, height: size.height)
            var small = Self.insetCell(
                inset, on: frame, clear: room, at: CallPreviewCorner(vertical: insetVertical, horizontal: insetEdge),
                anchor: anchor, ratio: ratio(inset))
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
    /// this person sends both, with `stripsFill`.
    func want(stripsFill: Bool, anyShape: Bool, ratio: (CallStageVideo) -> CGFloat) -> Want {
        isWhole && stripsFill ? .filling(anyShape: anyShape) : .whole(ratio(main))
    }

    /// The shape of the strip that the other of two pictures takes on a `screen` as the person sees it, next
    /// to a main picture of shape `mainRatio` (`line`), and in any shape with `anyShape` (`Want.room`). A screen
    /// too short to show both whole gets what `line` leaves.
    static func stripShape(onScreen screen: CGSize, mainRatio: CGFloat, anyShape: Bool) -> CGFloat {
        guard screen.width > 0, screen.height > 0 else { return CallStripShape.fallback }
        let frames = line(
            [.whole(mainRatio), .filling(anyShape: anyShape)], in: CGRect(origin: .zero, size: screen))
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
    /// a turned sender, follows the same rule and no reference shows it. FaceTime's cap keeps a camera that
    /// sends a fixed shape from showing a band of its picture, so a picture that takes any shape (`Want.room`)
    /// has no cap, and the pair fills the screen edge to edge.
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
        let leftOver = fills > 0 ? (room - whole * scale) / CGFloat(fills) : 0
        let fillLength = wants.contains(.fill) ? min(leftOver, short) : leftOver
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

    private static func insetCell(  // swiftlint:disable:this function_parameter_count
        _ video: CallStageVideo, on main: CGRect, clear room: CGRect, at corner: CallPreviewCorner,
        anchor: InsetAnchor, ratio: CGFloat
    ) -> Cell {
        let edge = corner.horizontal
        let top = corner.vertical == .top
        let side = min(main.width, main.height) * insetShare
        let size = CallStageLayout.fit(ratio, in: CGSize(width: side, height: side))
        if let fallen = anchor.fallen {
            return fallenInset(video, size: size, on: main, at: (corner, fallen))
        }
        if let turnedTop = anchor.turnedTop {
            // Inside the room, which keeps clear of the screen's edges and the call's buttons that a wide
            // screen's picture reaches under, and at least a margin in from the picture's own edge.
            let margin = PaeoniaSpacing.space16
            let x = edge == .leading
                ? max(main.minX + margin, room.minX) : min(main.maxX - margin, room.maxX) - size.width
            let y = top ? max(main.minY, turnedTop) : min(main.maxY - margin, room.maxY) - size.height
            return Cell(
                video: video, frame: CGRect(x: x, y: y, width: size.width, height: size.height),
                cornerRadius: size.width * insetRadiusShare, isInset: true)
        }
        let margin = min(insetMargin, side / 4)
        // Clear of what covers the picture's edge, while enough of it is clear to hold the inset.
        let clear = main.intersection(room)
        let corner = clear.width >= size.width + 2 * margin && clear.height >= size.height + 2 * margin ? clear : main
        // In the column of the camera group's ends: leading where the flashlight button starts, trailing where the
        // flip button ends.
        let x = edge == .leading
            ? main.minX + Self.controlsInset(overhang: max(0, room.minX - main.minX)) + anchor.leadingAlignment
            : main.maxX - Self.controlsInset(overhang: max(0, main.maxX - room.maxX)) - anchor.leadingAlignment
                - size.width
        let y = top ? corner.minY + margin : corner.maxY - margin - size.height
        return Cell(
            video: video, frame: CGRect(x: x, y: y, width: size.width, height: size.height),
            cornerRadius: size.width * insetRadiusShare, isInset: true)
    }

    /// The inset while the controls hide: in its picture's corner, as far in from the picture's edges as from the
    /// display's, so it never sits flush on a picture that starts mid-screen, and concentric with that corner. It
    /// rests clear of what stays under its span on that edge, such as the photo button or the pill.
    private static func fallenInset(
        _ video: CallStageVideo, size: CGSize, on main: CGRect, at place: (corner: CallPreviewCorner, fallen: Fallen)
    ) -> Cell {
        let fallen = place.fallen
        let top = place.corner.vertical == .top
        let edgeIn = CallHiddenCorners.edge
        let clear = main.insetBy(dx: edgeIn, dy: edgeIn).intersection(fallen.screen.insetBy(dx: edgeIn, dy: edgeIn))
        let corner = clear.isNull || clear.isEmpty ? main : clear
        let leads = place.corner.horizontal == .leading
        let x = leads ? corner.minX : corner.maxX - size.width
        let span = x...(x + size.width)
        var frame = CGRect(
            x: x,
            y: top
                ? max(corner.minY, fallen.chrome.rest(on: .top, span: span))
                : min(corner.maxY, fallen.chrome.rest(on: .bottom, span: span)) - size.height,
            width: size.width, height: size.height)
        // Turned, a notch sits on the side as the person sees it, so the inset steps in past it there.
        let clearance = CallOverlayChrome.clearance
        if let housing = fallen.chrome.pieces.first(where: { $0.part == .sensorHousing })?.rect
            .insetBy(dx: -clearance, dy: -clearance), housing.intersects(frame) {
            frame.origin.x = leads ? housing.maxX : housing.minX - size.width
        }
        // Concentric with its picture's corner, which is the display's where the picture reaches it.
        let mainRadii = CallDisplayCorner.radii(
            of: main, in: fallen.screen, display: fallen.displayRadius, small: splitRadius)
        let display = mainRadii.at(top: top, leading: leads)
        let radii = CallDisplayCorner.radii(of: frame, in: main, display: display, small: size.width * insetRadiusShare)
        let rounded = min(radii.at(top: top, leading: leads), min(size.width, size.height) / 2)
        return Cell(video: video, frame: frame, cornerRadius: rounded, isInset: true)
    }
}

private nonisolated extension RectangleCornerRadii {
    func at(top: Bool, leading: Bool) -> CGFloat {
        switch (top, leading) {
        case (true, true): topLeading
        case (true, false): topTrailing
        case (false, true): bottomLeading
        case (false, false): bottomTrailing
        }
    }
}
