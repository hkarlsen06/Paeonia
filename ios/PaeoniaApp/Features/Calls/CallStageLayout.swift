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
/// the middle, inside the room the controls leave. A fitted shared
/// screen takes what is left of that room beside the previews, or above or below them, whichever
/// lets it show larger. A phone on its side lays them out as the person sees the screen, then turns
/// them onto it.
nonisolated struct CallStageLayout {
    /// The previews stack from the corner along its side, or line up from it along its top or bottom
    /// edge.
    private enum Arrangement {
        case column
        case row
    }

    /// How the previews sit, and the box a fitted shared screen gets beside them.
    private struct Plan {
        var arrangement: Arrangement
        var scale: CGFloat
        var screenBox: CGRect
    }

    static let previewGap = PaeoniaSpacing.space8
    /// Between a fitted shared screen and the previews.
    private static let screenGap = PaeoniaSpacing.space12
    /// Previews never shrink below this, to fit beside each other or to give a shared screen room.
    private static let smallestScale: CGFloat = 0.6

    /// Each picture's place, which the call screen draws.
    let videos: [CallStageVideo: VideoTile]
    /// A camera that fills the screen alone but shows whole in a band of it, such as an upright phone's on a
    /// turned one, with the screen around it to fill with that video blurred (`CallVideoBackdrop`).
    let backdrop: Backdrop?

    struct Backdrop: Equatable {
        let video: CallStageVideo
        /// The screen's middle, on screen.
        let center: CGPoint
        /// The screen as the person sees it.
        let size: CGSize
    }

    /// The room the previews and a fitted shared screen leave around `safeArea`, on screen. With
    /// `controlsHeight`, the height of the controls' stack with the person's camera row, which sits
    /// `CallScreen.bottomPadding` above the bottom of the safe area, they leave room for the chevron's row and the
    /// controls. With nil, as while the controls are hidden, they leave none. The pill that stays while they hide
    /// sits on the bottom edge too (`CallPlacePillPlacement`). With `title`, a phone on its side holds the top bar
    /// along the edge that is the top to the person (`CallScreen`), and they also leave its row. The photo and the
    /// zoom slider that stay while the controls hide have `CallHiddenCorners.margins`.
    static func margins(
        safeArea insets: EdgeInsets, controlsHeight: CGFloat?, title: TurnedTitle? = nil
    ) -> EdgeInsets {
        let topBar = PaeoniaSpacing.compactButtonHeight + PaeoniaSpacing.space16
        let controls = controlsHeight.map { $0 + CallScreen.bottomPadding + PaeoniaSpacing.space16 }
        let side = (
            leading: insets.leading + PaeoniaSpacing.screenHorizontalPadding,
            trailing: insets.trailing + PaeoniaSpacing.screenHorizontalPadding)
        // The turned top bar keeps what sits under it as far off as the upright one does.
        let titleRoom = title.map { $0.inset + topBar }
        return EdgeInsets(
            // Turned, the top bar runs along another edge, so the screen's top keeps only the safe area.
            top: insets.top + (controlsHeight == nil || title != nil ? PaeoniaSpacing.space8 : topBar),
            leading: title?.turn == .right ? titleRoom ?? side.leading : side.leading,
            bottom: insets.bottom + (controls ?? PaeoniaSpacing.space24),
            trailing: title?.turn == .left ? titleRoom ?? side.trailing : side.trailing
        )
    }

    /// The top bar of a phone on its side, which runs down the screen's side that is the top to the person,
    /// `inset` in from it.
    struct TurnedTitle: Equatable {
        let turn: CallTurn
        let inset: CGFloat
    }

    /// `frame` is where the videos show on screen, `margins` the room around the previews and a fitted
    /// shared screen inside it, and `safeArea` the screen's own edges inside it, all on screen. `insetCorner`
    /// is where the person threw their inset, or nil for where it starts. The previews take their shapes from how the
    /// phone is held, which is `turn` unless `held` says otherwise. A photo lays the stage out already
    /// upright to the person, with `turn` at none.
    init(
        stage: CallStage, session: CallSession, in frame: CGRect, margins: EdgeInsets, safeArea: EdgeInsets,
        corner: CallPreviewCorner, turn: CallTurn, sharedScreen: CallSharedScreenMode, held: CallTurn? = nil,
        insetCorner: CallPreviewCorner? = nil, stripsFill: Bool = true, kept: CallKept? = nil
    ) {
        let held = held ?? turn
        let seen = turn.asSeen(frame.size)
        let safe = Self.inset(seen, by: turn.asSeen(safeArea))
        let room = Self.inset(seen, by: turn.asSeen(margins))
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
        let plan = Self.plan(sizes, in: room, corner: corner, screen: fitsScreen ? ratio : nil)
        let rects = Self.place(
            sizes.map { CGSize(width: $0.width * plan.scale, height: $0.height * plan.scale) },
            as: plan.arrangement, in: room, corner: corner)
        if stage.main == .partnerScreen {
            let box = sharedScreen == .full ? safe : plan.screenBox
            // In the box's own middle, a screen narrower than a wide room sat off to one side, such as
            // on an iPad, so it keeps as near the room's middle as the previews let it.
            let around = sharedScreen == .full ? box : room
            let fitted = Self.screen(ratio, in: box, nearest: CGPoint(x: around.midX, y: around.midY))
            regions = [Region(source: .partnerScreen, rect: fitted, role: .fill)]
        } else {
            regions = Self.mainRegions(stage, session: session, seen: seen, held: held, stripsFill: stripsFill)
        }
        backdrop = Self.band(in: regions, session: session, seen: seen).map {
            Backdrop(video: $0, center: onScreen(CGPoint(x: seen.width / 2, y: seen.height / 2)), size: seen)
        }
        regions += zip(previews, rects).map { Region(source: $0, rect: $1, role: .preview) }
        videos = Self.place(
            regions, session: session, sideways: held.isSideways,
            insetCorner: insetCorner ?? Self.insetCorner(stage, corner: corner, held: held),
            seen: Seen(
                room: room, screen: CGRect(origin: .zero, size: seen),
                displayRadius: CallDisplayCorner.radius(of: frame.size), frameWidth: frame.width, held: held,
                kept: kept, onScreen: onScreen),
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

    /// How previews of `sizes` sit in `room`: in a column as over a camera, or beside a fitted shared
    /// screen of shape `screen` in the arrangement that lets it show larger.
    private static func plan(
        _ sizes: [CGSize], in room: CGRect, corner: CallPreviewCorner, screen ratio: CGFloat?
    ) -> Plan {
        let column = Plan(arrangement: .column, scale: columnScale(sizes, height: room.height), screenBox: room)
        guard let ratio else { return column }
        let plans = [Arrangement.column, .row].compactMap {
            plan($0, beside: sizes, in: room, corner: corner, screen: ratio)
        }
        // On a tie the column wins, the way the previews sit over a camera.
        return plans.max { area(ratio, in: $0.screenBox) < area(ratio, in: $1.screenBox) } ?? column
    }

    /// A shared screen of shape `ratio` in `box`, as near `point` as the box lets it, as the person sees it.
    private static func screen(_ ratio: CGFloat, in box: CGRect, nearest point: CGPoint) -> CGRect {
        let size = fit(ratio, in: box.size)
        let center = center(of: size, in: box, nearest: point)
        return CGRect(
            x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    /// `size` less `insets`, from its top left corner.
    private static func inset(_ size: CGSize, by insets: EdgeInsets) -> CGRect {
        CGRect(
            x: insets.leading, y: insets.top,
            width: max(0, size.width - insets.leading - insets.trailing),
            height: max(0, size.height - insets.top - insets.bottom))
    }

    /// The scale that fits a column of previews of `sizes` into `height`, never above 1.
    private static func columnScale(_ sizes: [CGSize], height: CGFloat) -> CGFloat {
        let total = sizes.reduce(0) { $0 + $1.height } + previewGap * CGFloat(max(0, sizes.count - 1))
        return total > 0 ? max(smallestScale, min(1, height / total)) : 1
    }

    /// Previews of `sizes` in `room` arranged as `arrangement`, beside a fitted shared screen of shape
    /// `ratio`. They never grow past the scale a column over a camera takes, and shrink below it only as
    /// far as that lets the screen grow. Nil when a row of them can't fit across the room.
    private static func plan(
        _ arrangement: Arrangement, beside sizes: [CGSize], in room: CGRect, corner: CallPreviewCorner,
        screen ratio: CGFloat
    ) -> Plan? {
        let largest = columnScale(sizes, height: room.height)
        guard !sizes.isEmpty else { return Plan(arrangement: arrangement, scale: largest, screenBox: room) }
        switch arrangement {
        case .column:
            let across = sizes.map(\.width).max() ?? 0
            // At this scale and below, the column leaves the screen room for the room's whole height.
            let enough = (room.width - screenGap - room.height * ratio) / across
            let scale = min(largest, max(smallestScale, enough))
            let taken = across * scale + screenGap
            return Plan(arrangement: arrangement, scale: scale, screenBox: CGRect(
                x: corner.horizontal == .leading ? room.minX + taken : room.minX, y: room.minY,
                width: max(0, room.width - taken), height: room.height))
        case .row:
            let along = sizes.reduce(0) { $0 + $1.width }
            let widest = min(largest, (room.width - previewGap * CGFloat(sizes.count - 1)) / along)
            guard widest >= smallestScale else { return nil }
            let across = sizes.map(\.height).max() ?? 0
            // At this scale and below, the row leaves the screen room for the room's whole width.
            let enough = (room.height - screenGap - room.width / ratio) / across
            let scale = min(widest, max(smallestScale, enough))
            let taken = across * scale + screenGap
            return Plan(arrangement: arrangement, scale: scale, screenBox: CGRect(
                x: room.minX, y: corner.vertical == .top ? room.minY + taken : room.minY,
                width: room.width, height: max(0, room.height - taken)))
        }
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
        case .row: leading ? room.minX : room.maxX
        }
        return sizes.map { size in
            let rect: CGRect
            switch arrangement {
            case .column:
                rect = CGRect(
                    x: leading ? room.minX : room.maxX - size.width, y: top ? edge : edge - size.height,
                    width: size.width, height: size.height)
                edge += (top ? 1 : -1) * (size.height + previewGap)
            case .row:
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
