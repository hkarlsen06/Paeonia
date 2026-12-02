import SwiftUI

/// The corner of the call screen the previews sit in, as the person sees it. Held on its side, the
/// phone shows them in the corner that is top right to the person, wherever that is on the screen.
nonisolated struct CallPreviewCorner: Equatable, Sendable {
    var vertical: VerticalEdge
    var horizontal: HorizontalEdge

    /// Bottom right, above the row of the person's camera controls, so it never covers the flip button.
    static let initial = CallPreviewCorner(vertical: .bottom, horizontal: .trailing)

    /// The bottom corner on the side away from the call's buttons, until the person throws it elsewhere. The
    /// buttons run down the screen's bottom edge, which a phone turned left sees as its trailing side, so the
    /// previews start in its leading corner. Upright, or turned right, it is the trailing one (`initial`).
    static func starting(turn: CallTurn) -> CallPreviewCorner {
        turn == .left ? CallPreviewCorner(vertical: .bottom, horizontal: .leading) : initial
    }

    /// The corner that `point`, measured from the middle of what the person sees, is nearest.
    init(nearest point: CGPoint) {
        self.init(vertical: point.y < 0 ? .top : .bottom, horizontal: point.x < 0 ? .leading : .trailing)
    }

    init(vertical: VerticalEdge, horizontal: HorizontalEdge) {
        self.vertical = vertical
        self.horizontal = horizontal
    }
}

/// How the partner's shared screen shows while it is the big video. Fitted, it keeps its shape in the
/// room the controls and the previews leave, so nothing covers it. Full, it fills the safe area, and
/// the person's own preview fades out, while the partner's camera stays in the corner over it, as in
/// FaceTime.
nonisolated enum CallSharedScreenMode: Equatable, Sendable {
    case fitted
    case full

    /// Whether `preview` fades out over a big shared screen.
    func hides(_ preview: CallVideoSource) -> Bool {
        self == .full && preview == .local
    }
}

/// Where each video of the call screen shows. A camera fills the whole stage, or shows whole when its
/// picture is held the other way from the screen. The previews stack from the person's corner toward
/// the middle, resting on the overlay's pieces (`CallOverlayChrome`). A fitted shared screen takes the
/// largest room the pieces and the previews leave, with the previews in a column, along the corner's edge or in
/// the top bar's row, whichever lets it show largest. A phone on its side lays them out as the person sees the
/// screen, then turns them onto it.
nonisolated struct CallStageLayout {
    /// The previews stack from the corner along its side, or line up from it along its top or bottom
    /// edge, or along the top bar's row.
    private enum Arrangement {
        case column
        case row
        case topRow
    }

    /// How the previews sit, and the box a fitted shared screen gets beside them.
    private struct Plan {
        var arrangement: Arrangement
        var scale: CGFloat
        /// Where the previews sit together, as seen.
        var footprint: CGRect
        var screenBox: CGRect
    }

    static let previewGap = PaeoniaSpacing.space8
    /// Previews never shrink below this, to fit beside each other or to give a shared screen room.
    private static let smallestScale: CGFloat = 0.6

    /// Each picture's place, which the call screen draws.
    let videos: [CallStageVideo: VideoTile]
    /// A camera that fills the screen alone but shows whole in a band of it, such as an upright phone's on a
    /// turned one, with the screen around it to fill with that video blurred (`CallVideoBackdrop`).
    let backdrop: Backdrop?
    /// Where the previews sit together, on screen, or nil without any.
    let previews: CGRect?

    struct Backdrop: Equatable {
        let video: CallStageVideo
        /// The screen's middle, on screen.
        let center: CGPoint
        /// The screen as the person sees it.
        let size: CGSize
    }

    /// `frame` is where the videos show on screen, and `chrome` the overlay over them as the person sees it.
    /// `insetCorner` is where the person threw their inset, or nil for where it starts. The previews take their
    /// shapes from how the phone is held, which is `turn` unless `held` says otherwise. A photo lays the stage out
    /// already upright to the person, with `turn` at none. Tucked (`CallOverlayChrome.tuck`), the previews wait past
    /// the side edge.
    init(
        stage: CallStage, session: CallSession, in frame: CGRect, chrome: CallOverlayChrome,
        corner: CallPreviewCorner, turn: CallTurn, sharedScreen: CallSharedScreenMode, held: CallTurn? = nil,
        insetCorner: CallPreviewCorner? = nil, stripsFill: Bool = true
    ) {
        let held = held ?? turn
        let seen = turn.asSeen(frame.size)
        func onScreen(_ point: CGPoint) -> CGPoint {
            let turned = turn.onScreen(CGPoint(x: point.x - seen.width / 2, y: point.y - seen.height / 2))
            return CGPoint(x: frame.midX + turned.x, y: frame.midY + turned.y)
        }

        var regions: [Region] = []
        // Over a full shared screen the shown previews stack from the corner, and a hidden one waits
        // after them.
        let previews = stage.main == .partnerScreen
            ? stage.previews.filter { !sharedScreen.hides($0) } + stage.previews.filter { sharedScreen.hides($0) }
            : stage.previews
        let sizes = previews.map { $0.previewSize(in: session, sideways: held.isSideways) }
        // A shared screen is read, not looked at, so it shows whole. Cropped like a camera, its edges
        // went under the status bar and out of sight.
        let ratio = session.partnerScreenAspectRatio ?? CallVideoSource.phoneScreenAspectRatio
        // Over a full screen the previews sit as they do over a camera.
        let fitsScreen = stage.main == .partnerScreen && sharedScreen == .fitted
        let (rects, screenBox) = Self.previews(sizes, chrome: chrome, corner: corner, screen: fitsScreen ? ratio : nil)
        if stage.main == .partnerScreen {
            let box = sharedScreen == .full ? chrome.freeRoom(for: ratio, within: chrome.safe) : screenBox
            let fitted = Self.screen(ratio, in: box, nearest: CGPoint(x: seen.width / 2, y: seen.height / 2))
            regions = [Region(source: .partnerScreen, rect: fitted, role: .fill)]
        } else {
            regions = Self.mainRegions(stage, session: session, seen: seen, held: held, stripsFill: stripsFill)
        }
        backdrop = Self.band(in: regions, session: session, seen: seen).map {
            Backdrop(video: $0, center: onScreen(CGPoint(x: seen.width / 2, y: seen.height / 2)), size: seen)
        }
        self.previews = rects.first.map { first in
            turn.onScreen(rects.reduce(first) { $0.union($1) }, in: frame.size)
                .offsetBy(dx: frame.minX, dy: frame.minY)
        }
        regions += zip(previews, rects).map { Region(source: $0, rect: $1, role: .preview) }
        videos = Self.place(
            regions, session: session, sideways: held.isSideways,
            insetCorner: insetCorner ?? Self.insetCorner(stage, corner: corner, held: held),
            seen: Seen(
                room: chrome.freeRoom(), screen: CGRect(origin: .zero, size: seen),
                displayRadius: CallDisplayCorner.radius(of: frame.size), frameWidth: frame.width, held: held,
                fallen: chrome.isFallen ? chrome : nil, onScreen: onScreen),
            stripsFill: stripsFill)
    }

    /// The camera shown whole in a band of `seen` while it fills the screen alone, or nil.
    private static func band(in regions: [Region], session: CallSession, seen: CGSize) -> CallStageVideo? {
        guard regions.count == 1, let region = regions.first, region.role == .fill, region.source != .partnerScreen,
              case let .whole(video) = session.arrangement(of: region.source),
              region.rect.width < seen.width - 1 || region.rect.height < seen.height - 1
        else { return nil }
        return video
    }

    /// The previews' rects as seen, tucked past the side edge with `chrome.tuck`, and the room a fitted shared
    /// screen of shape `ratio` has beside them.
    private static func previews(
        _ sizes: [CGSize], chrome: CallOverlayChrome, corner: CallPreviewCorner, screen ratio: CGFloat?
    ) -> (rects: [CGRect], screenBox: CGRect) {
        let plan = plan(sizes, chrome: chrome, corner: corner, screen: ratio)
        var footprint = plan.footprint
        if let tuck = chrome.tuck {
            footprint.origin.x = tuck.corner.horizontal == .leading
                ? -footprint.width - previewGap : chrome.seen.width + previewGap
        }
        let scaled = sizes.map { CGSize(width: $0.width * plan.scale, height: $0.height * plan.scale) }
        let start = plan.arrangement == .topRow
            ? CallPreviewCorner(vertical: .top, horizontal: corner.horizontal) : corner
        return (place(scaled, as: plan.arrangement, in: footprint, corner: start), plan.screenBox)
    }

    /// How previews of `sizes` sit: in a column in `corner` as over a camera, or beside a fitted shared screen of
    /// shape `ratio` in the arrangement and at the scale that let it show largest. On a tie the top bar's row wins,
    /// then the column, then the larger previews.
    private static func plan(
        _ sizes: [CGSize], chrome: CallOverlayChrome, corner: CallPreviewCorner, screen ratio: CGFloat?
    ) -> Plan {
        let largest = largestScale(sizes, chrome: chrome, corner: corner)
        var column = plan(.column, sizes, scale: largest, chrome: chrome, corner: corner)
            ?? Plan(arrangement: .column, scale: largest, footprint: .zero, screenBox: .zero)
        guard let ratio else { return column }
        // Tucked previews leave the screen all the room.
        guard !sizes.isEmpty, chrome.tuck == nil else {
            column.screenBox = chrome.freeRoom(for: ratio)
            return column
        }
        let scales = stride(from: largest, through: smallestScale - 0.001, by: -0.1).map(\.self)
        // The top bar's row only where there is a top bar.
        let arrangements: [Arrangement] = chrome.rect(.title) == nil ? [.column, .row] : [.topRow, .column, .row]
        let plans = arrangements.flatMap { arrangement in
            scales.compactMap { plan(arrangement, sizes, scale: $0, chrome: chrome, corner: corner) }
        }.map { plan in
            var plan = plan
            plan.screenBox = chrome.freeRoom(for: ratio, besides: [plan.footprint])
            return plan
        }
        // The first of the largest, within a hundredth, keeps the order above.
        let best = plans.map { area(ratio, in: $0.screenBox) }.max() ?? 0
        return plans.first { area(ratio, in: $0.screenBox) >= best * 0.99 } ?? column
    }

    /// The scale that fits a column of previews of `sizes` between what rests on the top and bottom edges where it
    /// lands in `corner`, past what sits on that side, never above 1.
    private static func largestScale(
        _ sizes: [CGSize], chrome: CallOverlayChrome, corner: CallPreviewCorner
    ) -> CGFloat {
        let width = sizes.map(\.width).max() ?? 0
        let height = sizes.reduce(0) { $0 + $1.height } + previewGap * CGFloat(max(0, sizes.count - 1))
        let x = chrome.room(for: corner, size: CGSize(width: width, height: height)).minX
        return columnScale(sizes, height: chrome.height(at: x...(x + width)))
    }

    /// Previews of `sizes` at `scale` arranged as `arrangement`, or nil where they don't fit.
    private static func plan(
        _ arrangement: Arrangement, _ sizes: [CGSize], scale: CGFloat, chrome: CallOverlayChrome,
        corner: CallPreviewCorner
    ) -> Plan? {
        let gaps = previewGap * CGFloat(max(0, sizes.count - 1))
        let widest = (sizes.map(\.width).max() ?? 0) * scale, tallest = (sizes.map(\.height).max() ?? 0) * scale
        let size = switch arrangement {
        case .column: CGSize(width: widest, height: sizes.reduce(0) { $0 + $1.height } * scale + gaps)
        case .row, .topRow: CGSize(width: sizes.reduce(0) { $0 + $1.width } * scale + gaps, height: tallest)
        }
        let footprint: CGRect
        switch arrangement {
        case .column, .row:
            footprint = chrome.room(for: corner, size: size)
            let room = chrome.seen.width - chrome.base.leading - chrome.base.trailing
            guard arrangement == .column || size.width <= room else { return nil }
        case .topRow:
            let row = chrome.topRow
            guard size.width <= row.span.upperBound - row.span.lowerBound else { return nil }
            let x = corner.horizontal == .leading ? row.span.lowerBound : row.span.upperBound - size.width
            footprint = CGRect(origin: CGPoint(x: x, y: row.top), size: size)
        }
        return Plan(arrangement: arrangement, scale: scale, footprint: footprint, screenBox: .zero)
    }

    /// A shared screen of shape `ratio` in `box`, as near `point` as the box lets it, as the person sees it.
    private static func screen(_ ratio: CGFloat, in box: CGRect, nearest point: CGPoint) -> CGRect {
        let size = fit(ratio, in: box.size)
        let center = center(of: size, in: box, nearest: point)
        return CGRect(
            x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    /// The scale that fits a column of previews of `sizes` into `height`, never above 1.
    private static func columnScale(_ sizes: [CGSize], height: CGFloat) -> CGFloat {
        let total = sizes.reduce(0) { $0 + $1.height } + previewGap * CGFloat(max(0, sizes.count - 1))
        return total > 0 ? max(smallestScale, min(1, height / total)) : 1
    }

    /// Where previews of `sizes` sit in `room`, starting in `corner`, one after another toward the
    /// middle.
    private static func place(
        _ sizes: [CGSize], as arrangement: Arrangement, in room: CGRect, corner: CallPreviewCorner
    ) -> [CGRect] {
        let top = corner.vertical == .top
        let leading = corner.horizontal == .leading
        var edge = switch arrangement {
        case .column: top ? room.minY : room.maxY
        case .row, .topRow: leading ? room.minX : room.maxX
        }
        return sizes.map { size in
            let rect: CGRect
            switch arrangement {
            case .column:
                rect = CGRect(
                    x: leading ? room.minX : room.maxX - size.width, y: top ? edge : edge - size.height,
                    width: size.width, height: size.height)
                edge += (top ? 1 : -1) * (size.height + previewGap)
            case .row, .topRow:
                rect = CGRect(
                    x: leading ? edge : edge - size.width, y: top ? room.minY : room.maxY - size.height,
                    width: size.width, height: size.height)
                edge += (leading ? 1 : -1) * (size.width + previewGap)
            }
            return rect
        }
    }

    /// The big camera's size on a stage of size `stage`. It fills the stage, cropped at the edges, while
    /// its picture is held the same way as the screen. Held the other way, such as an upright phone's
    /// picture on an iPad on its side, filling showed only a band across the face, so it shows whole.
    /// A camera with a crop (`CallSession.crop`), such as a lone one in the partner's strip while the
    /// partner sends both, shows in its crop's shape, because no view crops a camera further than every
    /// other view does.
    static func camera(_ video: CallStageVideo, in session: CallSession, on stage: CGSize) -> CGSize {
        if session.crop(of: video) != nil {
            return fit(session.layoutAspectRatio(of: video, sideways: false), in: stage)
        }
        guard let aspectRatio = session.frameAspectRatio(of: video),
              (aspectRatio > 1) != (stage.width > stage.height)
        else { return stage }
        return fit(aspectRatio, in: stage)
    }

    /// The middle nearest `point` for a tile of `size` that stays inside `box`.
    private static func center(of size: CGSize, in box: CGRect, nearest point: CGPoint) -> CGPoint {
        CGPoint(
            x: min(max(point.x, box.minX + size.width / 2), box.maxX - size.width / 2),
            y: min(max(point.y, box.minY + size.height / 2), box.maxY - size.height / 2))
    }

    private static func area(_ aspectRatio: CGFloat, in box: CGRect) -> CGFloat {
        let size = fit(aspectRatio, in: box.size)
        return size.width * size.height
    }

    /// The largest size of the shape `aspectRatio` (width over height) that fits in `box`.
    static func fit(_ aspectRatio: CGFloat, in box: CGSize) -> CGSize {
        guard aspectRatio > 0, box.width > 0, box.height > 0 else { return box }
        return box.width / box.height > aspectRatio
            ? CGSize(width: box.height * aspectRatio, height: box.height)
            : CGSize(width: box.width, height: box.width / aspectRatio)
    }

    /// The corner a drag that ends at `point` on screen heads for.
    static func corner(nearest point: CGPoint, in frame: CGRect, turn: CallTurn) -> CallPreviewCorner {
        CallPreviewCorner(nearest: turn.asSeen(CGPoint(x: point.x - frame.midX, y: point.y - frame.midY)))
    }
}
