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
    }

    /// Where a video sits as the person sees the screen, and how much of the screen it has.
    struct Region {
        let source: CallVideoSource
        let rect: CGRect
        let role: CallTileRole
    }

    /// The videos that fill the screen, as the person sees it: a lone camera as it always sat, a
    /// video of two cameras with the whole screen to fit them in, or two videos in halves.
    static func mainRegions(_ stage: CallStage, session: CallSession, seen: CGSize, sideways: Bool) -> [Region] {
        guard let main = stage.main else { return [] }
        let bounds = CGRect(origin: .zero, size: seen)
        guard let second = stage.second else {
            return [Region(source: main, rect: fitted(main, session, in: bounds), role: .fill)]
        }
        let sources = [main, second]
        let ratio: (CallStageVideo) -> CGFloat = { session.layoutAspectRatio(of: $0, sideways: sideways) }
        let wants = sources.map { session.arrangement(of: $0).want(ratio: ratio) }
        return zip(sources, CallTileArrangement.line(wants, in: bounds)).map { source, rect in
            Region(source: source, rect: fitted(source, session, in: rect), role: .half)
        }
    }

    /// The corner the inset takes, on the side away from the previews while any are in a corner.
    static func insetEdge(_ stage: CallStage, corner: CallPreviewCorner) -> HorizontalEdge {
        guard !stage.previews.isEmpty else { return .leading }
        return corner.horizontal == .leading ? .trailing : .leading
    }

    /// Each region's pictures and the region's own tile, mapped onto the screen with `onScreen`.
    static func place(
        _ regions: [Region], session: CallSession, sideways: Bool, insetEdge: HorizontalEdge,
        onScreen: (CGPoint) -> CGPoint
    ) -> (tiles: [CallVideoSource: Tile], videos: [CallStageVideo: VideoTile]) {
        var tiles: [CallVideoSource: Tile] = [:]
        var videos: [CallStageVideo: VideoTile] = [:]
        for region in regions {
            let cells = session.arrangement(of: region.source).cells(
                in: region.rect, role: region.role, insetEdge: insetEdge
            ) { session.layoutAspectRatio(of: $0, sideways: sideways) }
            let bounds = cells.map(\.frame).reduce(CGRect.null) { $0.union($1) }
            tiles[region.source] = Tile(center: onScreen(CGPoint(x: bounds.midX, y: bounds.midY)), size: bounds.size)
            for cell in cells {
                videos[cell.video] = VideoTile(
                    center: onScreen(CGPoint(x: cell.frame.midX, y: cell.frame.midY)), size: cell.frame.size,
                    cornerRadius: cell.cornerRadius, isInset: cell.isInset, isClosed: cell.isClosed, trade: cell.trade)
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
