import SwiftUI

/// The corner of the call screen the previews sit in, as the person sees it. Held on its side, the
/// phone shows them in the corner that is top right to the person, wherever that is on the screen.
nonisolated struct CallPreviewCorner: Equatable, Sendable {
    var vertical: VerticalEdge
    var horizontal: HorizontalEdge

    /// Bottom right, above the row of the person's camera controls, so it never covers the flip button.
    static let initial = CallPreviewCorner(vertical: .bottom, horizontal: .trailing)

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
    struct Tile: Equatable {
        /// The middle of the tile on screen.
        var center: CGPoint
        /// The tile's size before it turns, upright to the person.
        var size: CGSize
    }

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

    /// Where the pill that says where the partner is goes while the stage holds it, on screen.
    struct PillSlot: Equatable {
        var center: CGPoint
        /// The pill wraps its words to fit.
        var maxWidth: CGFloat
    }

    /// Each video's place, whatever pictures it holds.
    let tiles: [CallVideoSource: Tile]
    /// Each picture's place, which the call screen draws.
    let videos: [CallStageVideo: VideoTile]
    let pill: PillSlot?

    /// The stage holds the pill beside a fitted shared screen, where the previews leave room, because
    /// above the controls it covered the screen. Turned, the call screen keeps it along the top edge there.
    /// While either phone sends both cameras it sits in the partner's picture instead, upright and turned,
    /// because the controls' rows leave no room for it above them.
    static func holdsPill(
        _ stage: CallStage, session: CallSession, sharedScreen: CallSharedScreenMode, turn: CallTurn,
        isHidden: Bool = false
    ) -> Bool {
        // While the controls hide the pill falls to the bottom edge (`CallHiddenCorners`).
        guard !isHidden else { return false }
        return holdsPillInPartnersTile(stage, session: session)
            || (stage.main == .partnerScreen && sharedScreen == .fitted && turn == .none)
    }

    private static func holdsPillInPartnersTile(_ stage: CallStage, session: CallSession) -> Bool {
        stage.main == .partner
            && (session.arrangement(of: .local).isInset || session.arrangement(of: .partner).isSplit)
    }

    /// The room the previews and a fitted shared screen leave around `safeArea`, on screen. With
    /// `controlsHeight`, the height of the controls' stack, which sits `CallScreen.bottomPadding` above the
    /// bottom of the safe area, they leave room for the chevron's row and the controls. With nil, as while
    /// the controls are hidden, they leave none. The pill above the controls sits on the bottom edge too
    /// (`CallPlacePillPlacement`). On a phone held as `titleTurn`, they also leave the row along the edge
    /// that is the top to the person, which holds the top bar (`CallScreen`), and as `rowTurn` the one along
    /// the edge that is the bottom, which holds the person's camera controls. The photo and the zoom
    /// slider that stay while the controls hide have `CallHiddenCorners.margins`.
    static func margins(
        safeArea insets: EdgeInsets, controlsHeight: CGFloat?, titleTurn: CallTurn = .none,
        rowTurn: CallTurn = .none
    ) -> EdgeInsets {
        let topBar = PaeoniaSpacing.compactButtonHeight + PaeoniaSpacing.space16
        let controls = controlsHeight.map { $0 + CallScreen.bottomPadding + PaeoniaSpacing.space16 }
        let title = PaeoniaSpacing.compactButtonHeight + PaeoniaSpacing.space12
        // The person's camera row runs along the edge that is the bottom to them.
        let row = title
        return EdgeInsets(
            top: insets.top + (controlsHeight == nil ? PaeoniaSpacing.space8 : topBar),
            leading: insets.leading + PaeoniaSpacing.screenHorizontalPadding
                + (titleTurn == .right ? title : 0) + (rowTurn == .left ? row : 0),
            bottom: insets.bottom + (controls ?? PaeoniaSpacing.space24),
            trailing: insets.trailing + PaeoniaSpacing.screenHorizontalPadding
                + (titleTurn == .left ? title : 0) + (rowTurn == .right ? row : 0)
        )
    }

    /// `frame` is where the videos show on screen, `margins` the room around the previews and a fitted
    /// shared screen inside it, and `safeArea` the screen's own edges inside it, all on screen. `pill` is
    /// the size of the pill the stage holds (`holdsPill`). The previews take their shapes from how the
    /// phone is held, which is `turn` unless `held` says otherwise. A photo lays the stage out already
    /// upright to the person, with `turn` at none.
    init(
        stage: CallStage, session: CallSession, in frame: CGRect, margins: EdgeInsets, safeArea: EdgeInsets,
        corner: CallPreviewCorner, turn: CallTurn, sharedScreen: CallSharedScreenMode, held: CallTurn? = nil,
        pill pillSize: CGSize? = nil, stripsFill: Bool = true, kept: CallKept? = nil
    ) {
        let held = held ?? turn
        let seen = turn.asSeen(frame.size)
        let safe = Self.inset(seen, by: turn.asSeen(safeArea))
        let room = Self.inset(seen, by: turn.asSeen(margins))
        func onScreen(_ point: CGPoint) -> CGPoint {
            let turned = turn.onScreen(CGPoint(x: point.x - seen.width / 2, y: point.y - seen.height / 2))
            return CGPoint(x: frame.midX + turned.x, y: frame.midY + turned.y)
        }

        let fills = session.fillsRoom(stripsFill: stripsFill)
        var regions: [Region] = []
        var pill: PillSlot?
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
        let previewRoom = Self.previewRoom(
            stage, session: session, seen: seen, room: room, sideways: held.isSideways, fills: fills)
        let plan = Self.plan(sizes, in: previewRoom, corner: corner, screen: fitsScreen ? ratio : nil)
        let rects = Self.place(
            sizes.map { CGSize(width: $0.width * plan.scale, height: $0.height * plan.scale) },
            as: plan.arrangement, in: previewRoom, corner: corner)
        if stage.main == .partnerScreen {
            let box = sharedScreen == .full ? safe : plan.screenBox
            // In the box's own middle, a screen narrower than a wide room sat off to one side, such as
            // on an iPad, so it keeps as near the room's middle as the previews let it.
            let around = sharedScreen == .full ? box : room
            let fitted = Self.screen(
                ratio, in: box, nearest: CGPoint(x: around.midX, y: around.midY), pill: pillSize,
                pillRoom: PillRoom(previews: rects, arrangement: plan.arrangement, room: room, corner: corner))
            regions = [Region(source: .partnerScreen, rect: fitted.frame, role: .fill)]
            pill = fitted.pill.map { PillSlot(center: onScreen($0.center), maxWidth: $0.maxWidth) }
        } else {
            regions = Self.mainRegions(
                stage, session: session, seen: seen, held: held, fills: fills)
            pill = Self.partnersTilePill(
                pillSize, stage: stage, session: session, regions: regions, room: room, onScreen: onScreen)
        }
        regions += zip(previews, rects).map { Region(source: $0, rect: $1, role: .preview) }
        let placed = Self.place(
            regions, session: session, sideways: held.isSideways,
            insetEdge: Self.insetEdge(stage, corner: corner, held: held),
            seen: Seen(
                room: room, screen: CGRect(origin: .zero, size: seen),
                displayRadius: CallDisplayCorner.radius(of: frame.size), frameWidth: frame.width, held: held,
                kept: kept, onScreen: onScreen),
            fills: fills)
        self.tiles = placed.tiles
        self.videos = placed.videos
        self.pill = pill
    }

    /// The pill at the top of the partner's picture, under the top bar, while the partner's tile holds it
    /// (`holdsPill`).
    private static func partnersTilePill(  // swiftlint:disable:this function_parameter_count
        _ size: CGSize?, stage: CallStage, session: CallSession, regions: [Region], room: CGRect,
        onScreen: (CGPoint) -> CGPoint
    ) -> PillSlot? {
        guard let size, holdsPillInPartnersTile(stage, session: session),
              let tile = regions.first(where: { $0.source == .partner })?.rect
        else { return nil }
        let top = max(tile.minY, room.minY)
        return PillSlot(
            center: onScreen(CGPoint(x: tile.midX, y: top + size.height / 2)),
            maxWidth: max(0, tile.width - 2 * PaeoniaSpacing.space16))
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

    /// A shared screen of shape `ratio` in `box`, as near `point` as the box lets it, and the slot of a
    /// pill of size `pill` beside it in `pillRoom`. When the previews leave no room, the screen makes
    /// room under it, such as in a voice call. All as the person sees them.
    private static func screen(
        _ ratio: CGFloat, in box: CGRect, nearest point: CGPoint, pill: CGSize?, pillRoom: PillRoom
    ) -> (frame: CGRect, pill: PillSlot?) {
        func fitted(in box: CGRect) -> CGRect {
            let size = fit(ratio, in: box.size)
            let center = center(of: size, in: box, nearest: point)
            return CGRect(
                x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
        }
        let screen = fitted(in: box)
        guard let pill else { return (screen, nil) }
        if let slot = pillRoom.slot(for: pill) { return (screen, slot) }
        // The capsule's bottom on the box's, and its tap margin as the gap above it.
        let margin = PresencePlacePill.tapMargin
        var shorter = box
        shorter.size.height = max(0, box.height - pill.height + margin)
        let shrunk = fitted(in: shorter)
        return (shrunk, PillSlot(
            center: CGPoint(x: shrunk.midX, y: box.maxY - pill.height / 2 + margin), maxWidth: shorter.width))
    }

    /// Where the pill can go after the previews beside a fitted shared screen, as the person sees it.
    private struct PillRoom {
        /// The narrowest a pill wraps to, about a short word a line.
        static let narrowest: CGFloat = 64

        let previews: [CGRect]
        let arrangement: Arrangement
        let room: CGRect
        let corner: CallPreviewCorner

        /// After the last preview, toward the middle. Under a column the pill keeps inside the column's
        /// edges and wraps to fit, and its capsule sits a preview's gap from the last one. Nil when the
        /// previews leave no room.
        func slot(for pill: CGSize) -> PillSlot? {
            guard let last = previews.last else { return nil }
            let stack = previews.reduce(last) { $0.union($1) }
            let leading = corner.horizontal == .leading
            let gap = CallStageLayout.previewGap
            switch arrangement {
            case .column:
                let half = pill.height / 2
                let away = gap + half - PresencePlacePill.tapMargin
                let y = corner.vertical == .top ? last.maxY + away : last.minY - away
                guard y - half >= room.minY, y + half <= room.maxY, stack.width >= Self.narrowest else { return nil }
                return PillSlot(center: CGPoint(x: stack.midX, y: y), maxWidth: stack.width)
            case .row:
                let edge = leading ? last.maxX + gap : last.minX - gap
                let span = leading ? room.maxX - edge : edge - room.minX
                guard span >= Self.narrowest else { return nil }
                let width = min(pill.width, span)
                return PillSlot(
                    center: CGPoint(x: leading ? edge + width / 2 : edge - width / 2, y: stack.midY), maxWidth: span)
            }
        }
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
    /// So does a picture that comes from a crop (`isCrop`), such as the main camera's while the
    /// second is still starting, because no cropped picture is cropped further.
    static func camera(_ aspectRatio: CGFloat?, isCrop: Bool, on stage: CGSize) -> CGSize {
        guard let aspectRatio, isCrop || (aspectRatio > 1) != (stage.width > stage.height)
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
