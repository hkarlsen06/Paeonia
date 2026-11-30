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
        /// A small picture over another, which stands out with an edge.
        var isInset: Bool
        /// A line with no picture to show (`CallTileArrangement.Cell.isClosed`).
        var isClosed: Bool
        var trade: ClosedRange<CGFloat>?
        /// How far the picture reaches past the room that the screen's edges and the call's controls leave,
        /// on each side as the person sees it, so what sits in the picture keeps clear of them.
        var overhang: EdgeInsets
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
    /// (`held`). With `mainFills`, the main one fills the screen behind this person's part, which still
    /// shows.
    static func mainRegions(
        _ stage: CallStage, session: CallSession, seen: CGSize, held: CallTurn, mainFills: Bool
    ) -> [Region] {
        guard let main = stage.main else { return [] }
        let bounds = CGRect(origin: .zero, size: seen)
        guard let second = stage.second else {
            return [Region(source: main, rect: fitted(main, session, in: bounds), role: .fill)]
        }
        let sources = held == .left && seen.width > seen.height ? [second, main] : [main, second]
        let ratio: (CallStageVideo) -> CGFloat = { session.layoutAspectRatio(of: $0, sideways: held.isSideways) }
        let wants = sources.map { session.arrangement(of: $0).want(ratio: ratio) }
        let parts = zip(sources, CallTileArrangement.line(wants, in: bounds)).map { source, rect in
            Region(source: source, rect: rect, role: .split)
        }
        guard mainFills else { return parts }
        return [Region(source: main, rect: fitted(main, session, in: bounds), role: .fill)]
            + parts.filter { $0.source != main }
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
        /// Where the call's top bar starts along the edge that is the top to the person, which on a phone on
        /// its side is the first button of the column.
        let headerTop: CGFloat
        /// How far in the call's buttons start their row (`CallStageLayout.buttonsAlignment`).
        let buttonsAlignment: CGFloat
        let onScreen: (CGPoint) -> CGPoint

        /// `safe` is the screen's own edges inside it, as the person sees them, and `held` how the phone is held.
        init(
            room: CGRect, safe: CGRect, frameWidth: CGFloat, held: CallTurn, onScreen: @escaping (CGPoint) -> CGPoint
        ) {
            self.room = room
            headerTop = safe.minY + PaeoniaSpacing.screenHorizontalPadding
            buttonsAlignment = CallStageLayout.buttonsAlignment(frameWidth: frameWidth, turn: held)
            self.onScreen = onScreen
        }

        /// How far `frame` reaches past the room on each side.
        func overhang(of frame: CGRect) -> EdgeInsets {
            EdgeInsets(
                top: max(0, room.minY - frame.minY), leading: max(0, room.minX - frame.minX),
                bottom: max(0, frame.maxY - room.maxY), trailing: max(0, frame.maxX - room.maxX))
        }
    }

    /// Each region's pictures and the region's own tile, mapped onto the screen.
    static func place(
        _ regions: [Region], session: CallSession, sideways: Bool, insetEdge: HorizontalEdge, seen: Seen
    ) -> (tiles: [CallVideoSource: Tile], videos: [CallStageVideo: VideoTile]) {
        var tiles: [CallVideoSource: Tile] = [:]
        var videos: [CallStageVideo: VideoTile] = [:]
        for region in regions {
            let cells = session.arrangement(of: region.source).cells(
                in: region.rect, role: region.role, insetEdge: insetEdge, room: seen.room,
                anchor: CallTileArrangement.InsetAnchor(
                    turnedTop: sideways ? seen.headerTop : nil, leadingAlignment: seen.buttonsAlignment)
            ) { session.layoutAspectRatio(of: $0, sideways: sideways) }
            let bounds = cells.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            let middle = seen.onScreen(CGPoint(x: bounds.midX, y: bounds.midY))
            tiles[region.source] = Tile(center: middle, size: bounds.size)
            for cell in cells {
                videos[cell.video] = VideoTile(
                    center: seen.onScreen(CGPoint(x: cell.frame.midX, y: cell.frame.midY)), size: cell.frame.size,
                    cornerRadius: cell.cornerRadius, isInset: cell.isInset, isClosed: cell.isClosed, trade: cell.trade,
                    overhang: seen.overhang(of: cell.frame))
            }
        }
        return (tiles, videos)
    }

    /// A lone camera fills `rect` or shows whole in it (`camera`). A video of two cameras fits them
    /// itself and keeps all of `rect`.
    private static func fitted(_ source: CallVideoSource, _ session: CallSession, in rect: CGRect) -> CGRect {
        guard case let .whole(video) = session.arrangement(of: source) else { return rect }
        let size = camera(session.frameAspectRatio(of: video), on: rect.size)
        return CGRect(
            x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height)
    }
}
