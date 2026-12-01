import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI

/// Where each picture goes in a photo of the call, and how a photo and every frame of its Live clip
/// are drawn. A photo is the call screen's stage as the person arranged it, so which video is big,
/// the previews' corner, and every picture's place, shape and rounded corners carry over, a video of
/// two cameras as its two pictures or its inset. The controls, the top bar and the place pill do not. Plum
/// fills what the videos leave. Every photo has one shape, 9:16 while the person holds the phone upright
/// and 16:9 while they hold it on its side, so the memory's photos match. The layout is
/// `CallStageLayout` run again on that canvas, which keeps the photo and the screen on one layout
/// calculation. `docs/calling-plan.md` has the decision.
nonisolated struct CallPhotoLayout: Equatable, Sendable {
    struct Tile: Equatable, Sendable {
        let video: CallStageVideo
        /// Measured from the canvas's top left, in points.
        let frame: CGRect
        let cornerRadius: CGFloat
        /// A picture that comes from a crop (`CallStageVideo.isCrop`) shows whole on plum, such as each of both
        /// cameras' and the lone camera beside them, because around a flip of the main camera or a turn
        /// of a phone the clip holds frames of more than one crop's shape and filling would cut one.
        let showsWhole: Bool
    }

    /// The canvas in points, upright as the person sees it.
    let size: CGSize
    /// In drawing order, the big video first.
    let tiles: [Tile]

    /// Nil while no picture of the stage has a frame to take, or while `screen` is unknown. `screen` is
    /// the call screen's size in points. The canvas is wide when the stage looks wide to the person,
    /// turned or on an iPad on its side, and its shorter side is the stage's, so the previews keep the
    /// size they have on screen.
    init?(stage: CallStage, session: CallSession, corner: CallPreviewCorner, turn: CallTurn, screen: CGSize) {
        let seen = turn.asSeen(screen)
        let shorter = min(seen.width, seen.height)
        guard shorter > 0 else { return nil }
        let size = seen.width > seen.height
            ? CGSize(width: shorter * 16 / 9, height: shorter)
            : CGSize(width: shorter, height: shorter * 16 / 9)
        let layout = CallStageLayout(
            stage: stage, session: session, in: CGRect(origin: .zero, size: size),
            margins: CallStageLayout.margins(safeArea: EdgeInsets(), controlsHeight: nil), safeArea: EdgeInsets(),
            corner: corner, turn: .none, sharedScreen: .fitted, held: turn, stripsFill: false)
        let tiles = stage.videos(in: session).compactMap { video -> Tile? in
            guard video.hasPicture(in: session), let tile = layout.videos[video] else { return nil }
            return Tile(
                video: video,
                frame: CGRect(
                    x: tile.center.x - tile.size.width / 2, y: tile.center.y - tile.size.height / 2,
                    width: tile.size.width, height: tile.size.height),
                cornerRadius: tile.cornerRadius,
                showsWhole: session.isCrop(video) && !session.isUncutting(video))
        }
        guard !tiles.isEmpty else { return nil }
        self.init(size: size, tiles: Self.lined(tiles, upWith: stage.main, corner: corner))
    }

    /// The previews beside a fitted shared screen, moved along their stack to start where the screen
    /// does on their corner's side. On the call screen they shrink until the screen fills its room, so
    /// they start level. The photo's canvas has no room for the controls, so its screen runs out of width
    /// first and sits in the middle of a taller room, and previews left at the room's edge stood above it.
    private static func lined(_ tiles: [Tile], upWith main: CallVideoSource?, corner: CallPreviewCorner) -> [Tile] {
        guard main == .partnerScreen, let screen = tiles.first(where: { $0.video == .partnerScreen })?.frame,
              let stack = tiles.filter({ $0.video != .partnerScreen }).map(\.frame)
                  .reduce(nil, { $0?.union($1) ?? $1 })
        else { return tiles }
        let isColumn = stack.maxX <= screen.minX || stack.minX >= screen.maxX
        let shift: CGSize = if isColumn {
            CGSize(width: 0, height: corner.vertical == .top
                ? min(screen.minY - stack.minY, max(0, screen.maxY - stack.maxY))
                : max(screen.maxY - stack.maxY, min(0, screen.minY - stack.minY)))
        } else {
            CGSize(width: corner.horizontal == .leading
                ? min(screen.minX - stack.minX, max(0, screen.maxX - stack.maxX))
                : max(screen.maxX - stack.maxX, min(0, screen.minX - stack.minX)), height: 0)
        }
        return tiles.map { tile in
            guard tile.video != .partnerScreen else { return tile }
            return Tile(
                video: tile.video, frame: tile.frame.offsetBy(dx: shift.width, dy: shift.height),
                cornerRadius: tile.cornerRadius, showsWhole: tile.showsWhole)
        }
    }

    init(size: CGSize, tiles: [Tile]) {
        self.size = size
        self.tiles = tiles
    }

    /// The canvas drawn `pixelSize` big, with each tile's `images` filling its place, upright and
    /// mirrored the way the call screen shows them. A tile without an image stays plum.
    func composited(_ images: [CallStageVideo: CIImage], pixelSize: CGSize) -> CIImage {
        let canvas = CGRect(origin: .zero, size: pixelSize)
        let scale = CGSize(width: pixelSize.width / size.width, height: pixelSize.height / size.height)
        var result = CIImage(color: CIColor(color: .paeoniaBackgroundPrimary)).cropped(to: canvas)
        for tile in tiles {
            guard let image = images[tile.video], image.extent.width > 0, image.extent.height > 0 else { continue }
            // Core Image counts from the bottom left, and the layout from the top left.
            let rect = CGRect(
                x: tile.frame.minX * scale.width, y: pixelSize.height - tile.frame.maxY * scale.height,
                width: tile.frame.width * scale.width, height: tile.frame.height * scale.height)
            let widthScale = rect.width / image.extent.width
            let heightScale = rect.height / image.extent.height
            let fill = tile.showsWhole ? min(widthScale, heightScale) : max(widthScale, heightScale)
            let placed = image
                .transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
                .transformed(by: CGAffineTransform(scaleX: fill, y: fill))
                .transformed(by: CGAffineTransform(
                    translationX: rect.midX - image.extent.width * fill / 2,
                    y: rect.midY - image.extent.height * fill / 2))
                .composited(over: CIImage(color: CIColor(color: .paeoniaBackgroundPrimary)))
                .cropped(to: rect)
            let mask = CIFilter.roundedRectangleGenerator()
            mask.extent = rect
            mask.radius = Float(tile.cornerRadius * scale.width)
            mask.color = .white
            let blend = CIFilter.blendWithAlphaMask()
            blend.inputImage = placed
            blend.backgroundImage = result
            blend.maskImage = mask.outputImage
            result = (blend.outputImage ?? result).cropped(to: canvas)
        }
        return result
    }
}

nonisolated extension CallStageVideo {
    /// This picture has a frame to take. A camera of this person's shows one once it has started, the
    /// partner's cameras once the first frame of their run has come, and their screen once its first
    /// frame has given it a shape.
    func hasPicture(in session: CallSession) -> Bool {
        switch self {
        case let .local(lane): !session.localCameras.isStarting(lane)
        case let .partner(lane):
            session.partnerPictures[lane].aspectRatio != nil && !session.partnerPictures[lane].isStarting
        case .partnerScreen: session.partnerScreenAspectRatio != nil
        }
    }
}
