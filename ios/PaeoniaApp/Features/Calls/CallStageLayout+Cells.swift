import SwiftUI

/// Where each picture of a video sits on the stage, from where the video itself sits.
nonisolated extension CallStageLayout {
    /// One picture's place, as `Tile` is a video's.
    struct VideoTile: Equatable {
        /// The middle of the picture on screen.
        var center: CGPoint
        /// The picture's size before it turns, upright to the person.
        var size: CGSize
        var cornerRadius: CGFloat
        /// Each corner's radius: the pictures that fill or share the screen are concentric with the display
        /// (`CallDisplayCorner`), and any other has `cornerRadius` all round.
        var corners: RectangleCornerRadii
        /// A small picture over another, which stands out with an edge.
        var isInset: Bool
        /// A line with no picture to show (`CallTileArrangement.Cell.isClosed`).
        var isClosed: Bool
        var trade: ClosedRange<CGFloat>?
        /// How far the picture reaches past the room that the screen's edges and the call's controls leave,
        /// on each side as the person sees it, so what sits in the picture keeps clear of them.
        var overhang: EdgeInsets

        /// This picture's place in a tile at `from`, moved and scaled with the tile to `to`, such as while
        /// a turning video's pictures hold where their tile was (`CallStageSpin.holds`). `sideways` says the
        /// screen's axes are the person's turned a quarter.
        func moved(from: Tile, to: Tile, sideways: Bool) -> Self {
            let scale = (
                x: to.size.width / max(1, from.size.width), y: to.size.height / max(1, from.size.height))
            let onScreen = sideways ? (x: scale.y, y: scale.x) : scale
            let radius = min(scale.x, scale.y)
            var moved = self
            moved.center = CGPoint(
                x: to.center.x + (center.x - from.center.x) * onScreen.x,
                y: to.center.y + (center.y - from.center.y) * onScreen.y)
            moved.size = CGSize(width: size.width * scale.x, height: size.height * scale.y)
            moved.cornerRadius = cornerRadius * radius
            moved.corners = RectangleCornerRadii(
                topLeading: corners.topLeading * radius, bottomLeading: corners.bottomLeading * radius,
                bottomTrailing: corners.bottomTrailing * radius, topTrailing: corners.topTrailing * radius)
            return moved
        }
    }

    /// Where a video sits as the person sees the screen, and how much of the screen it has.
    struct Region {
        let source: CallVideoSource
        let rect: CGRect
        let role: CallTileRole
    }

    /// The videos that fill the screen, as the person sees it: a lone camera as it always sat, a
    /// video of two cameras with the whole screen to fit them in, or two videos that share it along a
    /// line (`CallTileArrangement.line`), the partner's camera first. On a phone on its side the call's
    /// controls take the end of the line that is the screen's bottom, so this person's cameras take the
    /// other end, where their own controls fit beside them: first when the phone's top is to the left
    /// (`held`).
    static func mainRegions(
        _ stage: CallStage, session: CallSession, seen: CGSize, held: CallTurn, fills: (CallStageVideo) -> Bool
    ) -> [Region] {
        guard let main = stage.main else { return [] }
        let bounds = CGRect(origin: .zero, size: seen)
        guard let second = stage.second else {
            return [Region(source: main, rect: fitted(main, session, in: bounds), role: .fill)]
        }
        let sources = held == .left && seen.width > seen.height ? [second, main] : [main, second]
        let ratio: (CallStageVideo) -> CGFloat = { session.layoutAspectRatio(of: $0, sideways: held.isSideways) }
        let wants = sources.map { session.arrangement(of: $0).want(fills: fills, ratio: ratio) }
        return zip(sources, CallTileArrangement.line(wants, in: bounds)).map { source, rect in
            Region(source: source, rect: rect, role: .split)
        }
    }

    /// The corner the inset takes, on the side away from the previews while any are in a corner, and on
    /// a phone on its side away from the top bar.
    static func insetEdge(_ stage: CallStage, corner: CallPreviewCorner, held: CallTurn) -> HorizontalEdge {
        // The call's top bar is the left edge of the person's tile when the phone's top is to the left,
        // and the right edge when it is to the right.
        if held.isSideways { return held == .left ? .trailing : .leading }
        guard !stage.previews.isEmpty else { return .leading }
        return corner.horizontal == .leading ? .trailing : .leading
    }

    /// How far in the call's buttons start their row above (`CallControls.circleInset`), so on an upright
    /// phone the controls and the inset in a picture lead where the flashlight button does. A phone on its
    /// side lines its controls up with the chevron instead, so it has none.
    static func buttonsAlignment(frameWidth: CGFloat, turn: CallTurn) -> CGFloat {
        guard !turn.isSideways else { return 0 }
        let row = min(frameWidth - 2 * PaeoniaSpacing.screenHorizontalPadding, PaeoniaSpacing.focusedContentWidth)
        return CallControls.circleInset(rowWidth: row)
    }

    /// The screen as the person sees it: the room inside the safe area that the call's own controls
    /// leave (`CallStageLayout.margins`), and how a point of it lands on the screen.
    struct Seen {
        let room: CGRect
        /// Where the call's top bar ends along the edge that is the top to the person, which the turned inset
        /// stays clear of.
        let headerTop: CGFloat
        /// How far in the call's buttons start their row (`CallStageLayout.buttonsAlignment`).
        let buttonsAlignment: CGFloat
        let onScreen: (CGPoint) -> CGPoint
        /// The screen as the person sees it, and the radius of its corners.
        let screen: CGRect
        let displayRadius: CGFloat
        /// What stays while the controls hide, or nil while they show. The previews and the inset then sit in
        /// the corners of the room, concentric with the display (`CallHiddenCorners`).
        let kept: CallKept?

        /// `held` is how the phone is held.
        init(
            room: CGRect, screen: CGRect, displayRadius: CGFloat, frameWidth: CGFloat, held: CallTurn,
            kept: CallKept? = nil, onScreen: @escaping (CGPoint) -> CGPoint
        ) {
            self.kept = kept
            self.room = room
            self.screen = screen
            self.displayRadius = displayRadius
            headerTop = room.minY
            buttonsAlignment = CallStageLayout.buttonsAlignment(frameWidth: frameWidth, turn: held)
            self.onScreen = onScreen
        }

        /// How the inset falls into its picture's corner while the controls hide.
        var fallen: CallTileArrangement.Fallen? {
            kept.map { kept in
                CallTileArrangement.Fallen(
                    displayRadius: displayRadius, screen: screen,
                    trailingTop: kept.capture
                        ? CallHiddenCorners.captureInset(displayRadius: displayRadius) + CallHiddenCorners.button
                            + PaeoniaSpacing.space8
                        : 0)
            }
        }

        /// The radius of a preview at `frame` while the controls hide: concentric with the display's corner
        /// it sits near, and at least `small`.
        func concentricRadius(of frame: CGRect, small: CGFloat) -> CGFloat {
            let radii = CallDisplayCorner.radii(of: frame, in: screen, display: displayRadius, small: small)
            let radius = max(radii.topLeading, radii.topTrailing, radii.bottomLeading, radii.bottomTrailing)
            return min(radius, min(frame.width, frame.height) / 2)
        }

        /// How far `frame` reaches past the room on each side.
        func overhang(of frame: CGRect) -> EdgeInsets {
            EdgeInsets(
                top: max(0, room.minY - frame.minY), leading: max(0, room.minX - frame.minX),
                bottom: max(0, frame.maxY - room.maxY), trailing: max(0, frame.maxX - room.maxX))
        }
    }

    /// Each region's pictures and the region's own tile, mapped onto the screen.
    static func place(  // swiftlint:disable:this function_parameter_count
        _ regions: [Region], session: CallSession, sideways: Bool, insetEdge: HorizontalEdge, seen: Seen,
        fills: (CallStageVideo) -> Bool
    ) -> (tiles: [CallVideoSource: Tile], videos: [CallStageVideo: VideoTile]) {
        var tiles: [CallVideoSource: Tile] = [:]
        var videos: [CallStageVideo: VideoTile] = [:]
        for region in regions {
            let arrangement = session.arrangement(of: region.source)
            let cells = arrangement.cells(
                in: region.rect, role: region.role, insetEdge: insetEdge, room: seen.room,
                anchor: CallTileArrangement.InsetAnchor(
                    turnedTop: sideways ? seen.headerTop : nil, leadingAlignment: seen.buttonsAlignment,
                    fallen: seen.fallen),
                bothMain: session.partnerMainRatio, fills: fills
            ) { session.layoutAspectRatio(of: $0, sideways: sideways) }
            let bounds = cells.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            let middle = seen.onScreen(CGPoint(x: bounds.midX, y: bounds.midY))
            tiles[region.source] = Tile(center: middle, size: bounds.size)
            let isFallenPreview = seen.kept != nil && region.role == .preview && !arrangement.isSplit
            for cell in cells {
                let fallenRadius = seen.concentricRadius(of: cell.frame, small: cell.cornerRadius)
                videos[cell.video] = VideoTile(
                    center: seen.onScreen(CGPoint(x: cell.frame.midX, y: cell.frame.midY)), size: cell.frame.size,
                    cornerRadius: isFallenPreview ? fallenRadius : cell.cornerRadius,
                    corners: isFallenPreview
                        ? RectangleCornerRadii(uniform: fallenRadius)
                        : corners(of: cell, in: region, arrangement: arrangement, seen: seen),
                    isInset: cell.isInset, isClosed: cell.isClosed, trade: cell.trade,
                    overhang: seen.overhang(of: cell.frame))
            }
        }
        return (tiles, videos)
    }

    /// The room the previews take: while the partner's two cameras fill the screen, the corners of the
    /// smaller picture inside `room`, where FaceTime puts the person's own camera. Otherwise all of
    /// `room`.
    static func previewRoom(  // swiftlint:disable:this function_parameter_count
        _ stage: CallStage, session: CallSession, seen: CGSize, room: CGRect, sideways: Bool,
        fills: (CallStageVideo) -> Bool
    ) -> CGRect {
        let arrangement = session.arrangement(of: .partner)
        guard stage.main == .partner, stage.second == nil, case let .split(_, other) = arrangement else {
            return room
        }
        let cells = arrangement.cells(
            in: CGRect(origin: .zero, size: seen), role: .fill, insetEdge: .leading, fills: fills
        ) {
            session.layoutAspectRatio(of: $0, sideways: sideways)
        }
        guard let picture = cells.first(where: { $0.video == other })?.frame else { return room }
        let corners = room.intersection(picture.insetBy(dx: PaeoniaSpacing.space16, dy: PaeoniaSpacing.space16))
        return corners.isEmpty ? room : corners
    }

    /// A picture that shares the screen with another has corners concentric with the display. One that
    /// fills it alone stays square, because the display's own corners round it, and a small picture over
    /// another, a preview or the partner's shared screen, which rounds like a phone's, keeps its one radius.
    private static func corners(
        of cell: CallTileArrangement.Cell, in region: Region, arrangement: CallTileArrangement, seen: Seen
    ) -> RectangleCornerRadii {
        let shares = region.role == .split || arrangement.isSplit
        guard shares, !cell.isInset, !cell.isClosed else {
            return RectangleCornerRadii(uniform: cell.cornerRadius)
        }
        return CallDisplayCorner.radii(
            of: cell.frame, in: seen.screen, display: seen.displayRadius, small: CallTileArrangement.splitRadius)
    }

    /// A lone camera fills `rect` or shows whole in it (`camera`). A video of two cameras fits them
    /// itself and keeps all of `rect`.
    private static func fitted(_ source: CallVideoSource, _ session: CallSession, in rect: CGRect) -> CGRect {
        guard case let .whole(video) = session.arrangement(of: source) else { return rect }
        let size = camera(session.frameAspectRatio(of: video), isCrop: session.isCrop(video), on: rect.size)
        return CGRect(
            x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }
}
