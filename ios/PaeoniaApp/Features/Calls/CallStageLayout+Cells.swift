import SwiftUI

/// Where each picture of a video sits on the stage, from where the video itself sits.
nonisolated extension CallStageLayout {
    /// One picture's place.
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
        var trade: ClosedRange<CGFloat>?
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
        _ stage: CallStage, session: CallSession, seen: CGSize, held: CallTurn, stripsFill: Bool
    ) -> [Region] {
        guard let main = stage.main else { return [] }
        let bounds = CGRect(origin: .zero, size: seen)
        guard let second = stage.second else {
            return [Region(source: main, rect: fitted(main, session, in: bounds), role: .fill)]
        }
        let sources = held == .left && seen.width > seen.height ? [second, main] : [main, second]
        let ratio: (CallStageVideo) -> CGFloat = { session.layoutAspectRatio(of: $0, sideways: held.isSideways) }
        let wants = sources.map { source in
            let arrangement = session.arrangement(of: source)
            return arrangement.want(
                stripsFill: stripsFill, anyShape: session.takesAnyShape(arrangement.main), ratio: ratio)
        }
        return zip(sources, CallTileArrangement.line(wants, in: bounds)).map { source, rect in
            Region(source: source, rect: rect, role: .split)
        }
    }

    /// The middle of the gap between two pictures that share a turned screen side by side, from its leading edge
    /// as the person sees it, or nil. They are two videos, or the two cameras of one.
    static func seam(_ stage: CallStage, session: CallSession, seen: CGSize, held: CallTurn) -> CGFloat? {
        guard held.isSideways else { return nil }
        let pictures = mainRegions(stage, session: session, seen: seen, held: held, stripsFill: true)
            .flatMap { region in
                session.arrangement(of: region.source).cells(
                    in: region.rect, role: region.role, insetEdge: .leading, stripsFill: true,
                    anyShape: session.takesAnyShape
                ) { session.layoutAspectRatio(of: $0, sideways: true) }
            }
            .filter { !$0.isInset }.map(\.frame).sorted { $0.minX < $1.minX }
        return pictures.count == 2 ? (pictures[0].maxX + pictures[1].minX) / 2 : nil
    }

    /// The corner the inset starts in, until the person throws it to another: the top one on the side away
    /// from the previews while any are in a corner, and on a phone on its side the one at the screen's edge,
    /// below the top bar, so it only rises into the display's corner as the controls hide.
    static func insetCorner(_ stage: CallStage, corner: CallPreviewCorner, held: CallTurn) -> CallPreviewCorner {
        // This person's tile is first along the line when the phone's top is to the left (`mainRegions`).
        let edge: HorizontalEdge = if held.isSideways {
            held == .left ? .leading : .trailing
        } else if stage.previews.isEmpty {
            .leading
        } else {
            corner.horizontal == .leading ? .trailing : .leading
        }
        return CallPreviewCorner(vertical: .top, horizontal: edge)
    }

    /// How far in the person's camera group starts (`CallCameraControls.inset`), so on an upright
    /// phone the inset in a picture leads where the flashlight button does. A phone on its
    /// side lines its controls up with the chevron instead, so it has none.
    static func buttonsAlignment(frameWidth: CGFloat, turn: CallTurn) -> CGFloat {
        guard !turn.isSideways else { return 0 }
        let row = min(frameWidth - 2 * PaeoniaSpacing.screenHorizontalPadding, PaeoniaSpacing.focusedContentWidth)
        return CallCameraControls.inset(rowWidth: row)
    }

    /// The screen as the person sees it: the room the overlay's pieces leave (`CallOverlayChrome.freeRoom`), and
    /// how a point of it lands on the screen.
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
        /// The overlay while the controls hide, or nil while they show. The previews and the inset then sit in
        /// the corners, concentric with the display.
        let fallen: CallOverlayChrome?

        /// `held` is how the phone is held.
        init(
            room: CGRect, screen: CGRect, displayRadius: CGFloat, frameWidth: CGFloat, held: CallTurn,
            fallen: CallOverlayChrome? = nil, onScreen: @escaping (CGPoint) -> CGPoint
        ) {
            self.fallen = fallen
            self.room = room
            self.screen = screen
            self.displayRadius = displayRadius
            headerTop = room.minY
            buttonsAlignment = CallStageLayout.buttonsAlignment(frameWidth: frameWidth, turn: held)
            self.onScreen = onScreen
        }

        /// How the inset falls into its picture's corner while the controls hide.
        var fallenInset: CallTileArrangement.Fallen? {
            fallen.map { CallTileArrangement.Fallen(displayRadius: displayRadius, screen: screen, chrome: $0) }
        }

        /// The radius of a preview at `frame` while the controls hide: concentric with the display's corner
        /// it sits near, and at least `small`.
        func concentricRadius(of frame: CGRect, small: CGFloat) -> CGFloat {
            let radii = CallDisplayCorner.radii(of: frame, in: screen, display: displayRadius, small: small)
            let radius = max(radii.topLeading, radii.topTrailing, radii.bottomLeading, radii.bottomTrailing)
            return min(radius, min(frame.width, frame.height) / 2)
        }
    }

    /// Each region's pictures, mapped onto the screen.
    static func place(  // swiftlint:disable:this function_parameter_count
        _ regions: [Region], session: CallSession, sideways: Bool, insetCorner: CallPreviewCorner, seen: Seen,
        stripsFill: Bool
    ) -> [CallStageVideo: VideoTile] {
        var videos: [CallStageVideo: VideoTile] = [:]
        for region in regions {
            let arrangement = session.arrangement(of: region.source)
            let cells = viewfinderCells(in: region, session: session) ?? arrangement.cells(
                in: region.rect, role: region.role, insetEdge: insetCorner.horizontal,
                insetVertical: insetCorner.vertical, room: seen.room,
                anchor: CallTileArrangement.InsetAnchor(
                    turnedTop: sideways ? seen.headerTop : nil, leadingAlignment: seen.buttonsAlignment,
                    fallen: seen.fallenInset),
                stripsFill: stripsFill, anyShape: session.takesAnyShape
            ) { session.layoutAspectRatio(of: $0, sideways: sideways) }
            let isFallenPreview = seen.fallen != nil && region.role == .preview && !arrangement.isSplit
            for cell in cells {
                let fallenRadius = seen.concentricRadius(of: cell.frame, small: cell.cornerRadius)
                videos[cell.video] = VideoTile(
                    center: seen.onScreen(CGPoint(x: cell.frame.midX, y: cell.frame.midY)), size: cell.frame.size,
                    cornerRadius: isFallenPreview ? fallenRadius : cell.cornerRadius,
                    corners: isFallenPreview
                        ? RectangleCornerRadii(uniform: fallenRadius)
                        : corners(of: cell, in: region, arrangement: arrangement, seen: seen),
                    isInset: cell.isInset, trade: cell.trade)
            }
        }
        return videos
    }

    private static func viewfinderCells(in region: Region, session: CallSession) -> [CallTileArrangement.Cell]? {
        guard region.source == .local, region.role == .preview, let framing = session.localViewfinderFraming
        else { return nil }
        return CallCameraLane.allCases.compactMap { lane in
            framing.frame(for: lane, in: region.rect).map {
                CallTileArrangement.Cell(
                    video: .local(lane), frame: $0, cornerRadius: CallVideoSource.previewRadius)
            }
        }
    }

    func partnerFraming(in frame: CGRect, turn: CallTurn) -> CallCameraFraming? {
        CallCameraFraming(CallByLane { lane in
            guard let tile = videos[.partner(lane)] else { return nil }
            let center = turn.asSeen(CGPoint(x: tile.center.x - frame.midX, y: tile.center.y - frame.midY))
            return CGRect(
                x: center.x - tile.size.width / 2, y: center.y - tile.size.height / 2,
                width: tile.size.width, height: tile.size.height)
        })
    }

    /// A picture that shares the screen with another has corners concentric with the display. One that
    /// fills it alone stays square, because the display's own corners round it, and a small picture over
    /// another, a preview or the partner's shared screen, which rounds like a phone's, keeps its one radius.
    private static func corners(
        of cell: CallTileArrangement.Cell, in region: Region, arrangement: CallTileArrangement, seen: Seen
    ) -> RectangleCornerRadii {
        let shares = region.role == .split || (region.role == .fill && arrangement.isSplit)
        guard shares, !cell.isInset else {
            return RectangleCornerRadii(uniform: cell.cornerRadius)
        }
        return CallDisplayCorner.radii(
            of: cell.frame, in: seen.screen, display: seen.displayRadius, small: CallTileArrangement.splitRadius)
    }

    /// A lone camera fills `rect` or shows whole in it (`camera`). A video of two cameras fits them
    /// itself and keeps all of `rect`.
    private static func fitted(_ source: CallVideoSource, _ session: CallSession, in rect: CGRect) -> CGRect {
        guard case let .whole(video) = session.arrangement(of: source) else { return rect }
        let size = camera(video, in: session, on: rect.size)
        return CGRect(
            x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }
}
