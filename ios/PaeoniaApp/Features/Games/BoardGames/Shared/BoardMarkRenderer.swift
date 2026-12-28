import PencilKit
import UIKit

/// Turns a stored mark into the template image the boards tint. A mark is a
/// `PKDrawing` made on a square canvas of `canvasSide` points, kept on the server
/// as base64 data of at most `maximumByteCount` bytes.
nonisolated enum BoardMarkRenderer {
    /// The side, in points, of the square canvas every mark is stored on. The
    /// editor scales its own canvas to this size before saving, and the renderer
    /// draws exactly this square, so a mark looks the same on every phone.
    static let canvasSide: CGFloat = 256
    /// Pixels on each side of the rendered image. A mark can be drawn large over
    /// a won small board in Ultimate Tic-Tac-Toe, so this is not much smaller than
    /// the canvas.
    static let pixelSide: CGFloat = 256
    /// The most raw drawing data the server keeps for a mark (`set_board_game_mark`).
    static let maximumByteCount = 48 * 1_024
    /// The smallest square a mark is cropped to, so a tiny mark is enlarged at
    /// most twice and its strokes stay thin.
    static let minimumCropSide: CGFloat = canvasSide / 2
    /// Room left around the strokes, as a share of the cropped square's side.
    static let cropPadding: CGFloat = 0.06
    /// Pixels on each side of a mark's icon, which a row shows at most 24 points wide.
    static let iconPixelSide: CGFloat = 96
    /// The thinnest line in an icon, as a share of its side, so a thin mark is as easy
    /// to see as the symbols on the rows beside it.
    static let iconLineShare: CGFloat = 0.08
    /// The smallest square an icon is cropped to, so a single dot stays a dot.
    static let minimumIconCropSide: CGFloat = canvasSide / 16

    /// NSCache is thread safe, so sharing this one instance across actors is safe.
    nonisolated(unsafe) private static let cache: NSCache<NSString, UIImage> = {
        let cache = NSCache<NSString, UIImage>()
        cache.totalCostLimit = 2 * 1_024 * 1_024
        return cache
    }()

    /// True when the server accepts a mark of this size.
    static func fits(_ data: Data) -> Bool {
        data.count <= maximumByteCount
    }

    static func cachedImage(forKey key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    /// Forgets every picture. A privacy purge calls it with the data it removes.
    static func removeAll() {
        cache.removeAllObjects()
    }

    /// The drawing as a template image, or nil when `data` is not a drawing or has
    /// no strokes. The image has no background and is a square cropped around the
    /// strokes, so a mark drawn small or off to one side still fills its piece.
    /// A `cacheKey` such as "<userID>:<updatedAt>" keeps the image in
    /// memory and returns it on the next call without drawing again.
    @concurrent
    static func image(from data: Data, cacheKey: String? = nil) async -> UIImage? {
        if let cacheKey, let cached = cachedImage(forKey: cacheKey) {
            return cached
        }
        guard let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty else { return nil }
        var rendered: UIImage?
        // The canvas is always light, so literal ink colors render as drawn.
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let crop = cropRect(around: drawing.bounds)
            rendered = drawing.image(from: crop, scale: pixelSide / crop.width)
        }
        guard let image = rendered?.withRenderingMode(.alwaysTemplate) else { return nil }
        if let cacheKey {
            cache.setObject(image, forKey: cacheKey as NSString, cost: Int(pixelSide * pixelSide) * 4)
        }
        return image
    }

    /// The mark as a template image for the small icon on a row. It is cropped to its
    /// strokes whatever their size, and thin strokes are drawn thicker, because the board's
    /// image leaves a tiny or thin mark hard to see at that size.
    @concurrent
    static func iconImage(from data: Data, cacheKey: String) async -> UIImage? {
        let iconKey = "icon:\(cacheKey)"
        if let cached = cachedImage(forKey: iconKey) {
            return cached
        }
        guard let drawing = try? PKDrawing(data: data), !drawing.strokes.isEmpty else { return nil }
        let bounds = drawing.bounds
        let line = max(bounds.width, bounds.height, minimumIconCropSide) * iconLineShare
        let thick = PKDrawing(strokes: drawing.strokes.map { $0.thickened(to: line) })
        var rendered: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            let ink = thick.bounds
            let side = max(ink.width, ink.height, minimumIconCropSide)
            let crop = CGRect(x: ink.midX - side / 2, y: ink.midY - side / 2, width: side, height: side)
            rendered = thick.image(from: crop, scale: iconPixelSide / side)
        }
        guard let image = rendered?.withRenderingMode(.alwaysTemplate) else { return nil }
        cache.setObject(image, forKey: iconKey as NSString, cost: Int(iconPixelSide * iconPixelSide) * 4)
        return image
    }

    /// A square centered on `bounds`, with padding, no smaller than
    /// `minimumCropSide`.
    static func cropRect(around bounds: CGRect) -> CGRect {
        let side = max(max(bounds.width, bounds.height) / (1 - 2 * cropPadding), minimumCropSide)
        return CGRect(x: bounds.midX - side / 2, y: bounds.midY - side / 2, width: side, height: side)
    }
}

private nonisolated extension PKStroke {
    /// The same line, at least `width` wide.
    func thickened(to width: CGFloat) -> PKStroke {
        let scale = hypot(transform.a, transform.b)
        guard scale > 0 else { return self }
        let least = width / scale
        guard path.contains(where: { min($0.size.width, $0.size.height) < least }) else { return self }
        let points = path.map { point in
            PKStrokePoint(
                location: point.location,
                timeOffset: point.timeOffset,
                size: CGSize(width: max(point.size.width, least), height: max(point.size.height, least)),
                opacity: point.opacity,
                force: point.force,
                azimuth: point.azimuth,
                altitude: point.altitude
            )
        }
        return PKStroke(
            ink: ink,
            path: PKStrokePath(controlPoints: points, creationDate: path.creationDate),
            transform: transform,
            mask: mask,
            randomSeed: randomSeed
        )
    }
}
