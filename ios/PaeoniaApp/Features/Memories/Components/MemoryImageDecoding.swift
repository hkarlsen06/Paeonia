import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Decodes memory photos at display size and keeps the results in memory, so
/// scrolling the timeline never decodes a full camera photo on the main thread.
nonisolated enum MemoryImageDecoding {
    /// Views read the cache in `init`, before the environment's display scale exists, so
    /// pixel sizes use a fixed 3x scale. 2x screens decode a little more than they need.
    private static let referenceScale: CGFloat = 3
    private static let maxPixelSizeLimit = 2_048

    /// Longest side of a photo in a full-screen viewer, where it can zoom.
    static let fullScreenMaxPixelSize = 4_096
    /// Longest side of a photo this app uploads, so a partner's photo decoded at this
    /// size keeps every pixel it was sent with, and a bigger file decodes no bigger.
    static let uploadedPhotoMaxPixelSize = Int(ImageCompressor.maxDimension)
    /// A file whose header claims more pixels than this is not decoded. It is well above
    /// a 48-megapixel camera photo picked on this phone.
    private static let maxSourcePixelCount = 128_000_000
    /// ImageIO cannot shrink a GIF while it decodes it, so a GIF frame is always built at
    /// full size first. 4096 by 4096 is 64 MB.
    private static let maxGIFPixelCount = 4_096 * 4_096
    /// A GIF bigger than this shows one frame instead of playing. 2048 by 2048 is 16 MB a frame.
    private static let maxAnimatedPixelCount = 2_048 * 2_048

    private static let cache = PurgeableImageCache()

    /// Read before loading a photo to store, so a privacy purge since keeps it out.
    static var generation: PurgeableImageCache.Generation {
        cache.generation
    }

    /// Longest-side pixel size for an aspect-fill photo in a frame this many points tall.
    /// Frames are wider than tall, so 1.5x the height covers the width in practice.
    static func maxPixelSize(forHeight height: CGFloat) -> Int {
        min(Int((max(height * 1.5, 160) * referenceScale).rounded(.up)), maxPixelSizeLimit)
    }

    static func cachedImage(
        for mediaAssetID: UUID, context: MediaReadContext = .init(.memory), maxPixelSize: Int
    ) -> UIImage? {
        guard let key = context.cacheKey(for: mediaAssetID) else { return nil }
        return cache.image(forKey: "\(key.name)-\(maxPixelSize)")
    }

    /// Drops every decoded photo. The privacy purge calls this on sign-out and when a relationship ends.
    static func removeAll() {
        cache.removeAll()
    }

    static func remove(_ mediaAssetID: UUID) {
        cache.removeVariants(of: mediaAssetID)
    }

    static func removeObsolete(for scope: MediaCacheScope) {
        cache.removeObsolete(for: scope)
    }

    static func store(
        _ image: UIImage,
        for mediaAssetID: UUID,
        context: MediaReadContext = .init(.memory),
        maxPixelSize: Int,
        generation: PurgeableImageCache.Generation
    ) {
        guard let key = context.cacheKey(for: mediaAssetID) else { return }
        cache.store(image, forKey: "\(key.name)-\(maxPixelSize)", generation: generation)
    }

    /// Decodes `data` straight to a thumbnail whose longest side is at most
    /// `maxPixelSize`, without ever building the full-size bitmap. Runs off the main actor.
    /// Every picture that comes from the partner or the server decodes through here, so
    /// its pixel size in the file never decides how much memory this phone uses.
    @concurrent
    static func downsample(_ data: Data, maxPixelSize: Int) async -> UIImage? {
        downsampledImage(data, maxPixelSize: maxPixelSize).map { UIImage(cgImage: $0) }
    }

    /// `downsample` for a caller that has to decode right away, such as an initializer.
    /// Use it only for small pictures.
    static func downsampledImage(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = source(of: data), let pixels = pixelCount(of: source),
              pixels <= Double(isGIF(source) ? maxGIFPixelCount : maxSourcePixelCount)
        else {
            return nil
        }

        let thumbnailOptions = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ] as CFDictionary
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions)
    }

    /// Whether `AnimatedImageView` may play this GIF. Playback decodes every frame at
    /// full size, so a GIF bigger than `maxAnimatedPixelCount` shows one smaller frame.
    /// Reads only the header.
    static func playsAnimated(_ data: Data) -> Bool {
        guard let source = source(of: data), let pixels = pixelCount(of: source) else {
            return false
        }
        return pixels <= Double(maxAnimatedPixelCount)
    }

    private static func source(of data: Data) -> CGImageSource? {
        CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    }

    private static func isGIF(_ source: CGImageSource) -> Bool {
        CGImageSourceGetType(source) == UTType.gif.identifier as CFString
    }

    /// The pixels the header says the first frame has. A GIF also names a canvas that
    /// every frame is drawn onto, so the larger of the two counts. In `Double`, because
    /// two 32-bit sides can overflow an `Int` product.
    private static func pixelCount(of source: CGImageSource) -> Double? {
        let frame = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        guard let width = frame?[kCGImagePropertyPixelWidth] as? Int,
              let height = frame?[kCGImagePropertyPixelHeight] as? Int
        else {
            return nil
        }
        var pixels = Double(width) * Double(height)
        let container = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        if let gif = container?[kCGImagePropertyGIFDictionary] as? [CFString: Any],
           let canvasWidth = gif[kCGImagePropertyGIFCanvasPixelWidth] as? Int,
           let canvasHeight = gif[kCGImagePropertyGIFCanvasPixelHeight] as? Int {
            pixels = max(pixels, Double(canvasWidth) * Double(canvasHeight))
        }
        return pixels
    }

}
