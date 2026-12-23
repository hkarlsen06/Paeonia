import Foundation
import ImageIO
import UIKit
import UniformTypeIdentifiers

/// Utility for compressing images before upload.
/// This follows Tidex's JPEG path: downscale large images, then reduce quality
/// only as much as needed to stay within a predictable byte budget.
///
/// Compression decodes the full image and encodes several JPEGs, which takes long
/// enough to freeze the UI. The type is `nonisolated` so it can run anywhere.
nonisolated enum ImageCompressor {
    nonisolated struct CompressedImage: Equatable, Sendable {
        let data: Data
        let mediaType: String
        let fileExtension: String
        let width: Int
        let height: Int
    }

    private nonisolated struct JPEGCompressionResult {
        let data: Data
        let pixelSize: PixelSize
    }

    private nonisolated struct PixelSize {
        let width: Int
        let height: Int
    }

    nonisolated enum CompressionError: Error, Equatable, Sendable {
        /// An animated GIF over `maxAnimatedGIFBytes`.
        case animatedGIFTooBig
        /// The data is not an image.
        case unreadable
    }

    static let maxDimension: CGFloat = 1_568
    static let maxUploadBytes = 1_500_000
    /// Under the server's 10 MiB image limit, and the copy says "8 MB".
    static let maxAnimatedGIFBytes = 8_000_000
    private static let defaultQuality: CGFloat = 0.8
    private static let minimumQuality: CGFloat = 0.45
    private static let iterativeDownscaleFactor: CGFloat = 0.85
    private static let minimumDimension: CGFloat = 512

    static func compress(_ imageData: Data, quality: CGFloat = defaultQuality) -> CompressedImage? {
        // Downsample straight through ImageIO so a 48 MP HEIC/JPEG never allocates a ~192 MB
        // full-resolution RGBA bitmap before shrinking to `maxDimension`.
        if let source = CGImageSourceCreateWithData(imageData as CFData, nil) {
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: Int(maxDimension),
            ]
            if let thumbnail = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) {
                return compress(UIImage(cgImage: thumbnail), quality: quality)
            }
        }
        guard let image = UIImage(data: imageData) else {
            return nil
        }

        return compress(image, quality: quality)
    }

    /// Keeps an animated GIF (more than one frame) byte for byte, so it still moves when
    /// it arrives. Anything else, a one-frame GIF included, becomes a JPEG as in `compress`.
    static func compressKeepingAnimation(_ data: Data) throws -> CompressedImage {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           CGImageSourceGetType(source) == UTType.gif.identifier as CFString,
           case let frames = CGImageSourceGetCount(source), frames > 1 {
            guard data.count <= maxAnimatedGIFBytes else { throw CompressionError.animatedGIFTooBig }
            let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
            guard let width = properties?[kCGImagePropertyPixelWidth] as? Int,
                  let height = properties?[kCGImagePropertyPixelHeight] as? Int
            else { throw CompressionError.unreadable }
            guard EncryptedMediaMetadata.canDecode(frames: frames, width: width, height: height) else {
                throw CompressionError.animatedGIFTooBig
            }
            return CompressedImage(
                data: data, mediaType: "image/gif", fileExtension: "gif", width: width, height: height
            )
        }
        guard let compressed = compress(data) else { throw CompressionError.unreadable }
        return compressed
    }

    static func compress(_ image: UIImage, quality: CGFloat = defaultQuality) -> CompressedImage? {
        guard let result = compressedJPEGData(for: image, preferredQuality: quality) else {
            return nil
        }

        return CompressedImage(
            data: result.data,
            mediaType: "image/jpeg",
            fileExtension: "jpg",
            width: result.pixelSize.width,
            height: result.pixelSize.height
        )
    }

    private static func compressedJPEGData(
        for image: UIImage,
        preferredQuality: CGFloat
    ) -> JPEGCompressionResult? {
        let maxSide = max(image.size.width, image.size.height)
        guard maxSide > 0 else {
            return nil
        }

        var currentMaxDimension = min(maxSide, maxDimension)
        var bestAttempt: JPEGCompressionResult?

        while true {
            let scaledImage = resize(image, maxDimension: currentMaxDimension)
            let pixelSize = pixelSize(for: scaledImage)

            for quality in compressionQualities(startingAt: preferredQuality) {
                guard let data = scaledImage.jpegData(compressionQuality: quality) else {
                    continue
                }

                bestAttempt = JPEGCompressionResult(data: data, pixelSize: pixelSize)
                if data.count <= maxUploadBytes {
                    return JPEGCompressionResult(data: data, pixelSize: pixelSize)
                }
            }

            guard currentMaxDimension > minimumDimension else {
                break
            }

            let nextDimension = floor(currentMaxDimension * iterativeDownscaleFactor)
            guard nextDimension < currentMaxDimension else {
                break
            }
            currentMaxDimension = max(minimumDimension, nextDimension)
        }

        guard let bestAttempt, bestAttempt.data.count <= maxUploadBytes else {
            return nil
        }

        return bestAttempt
    }

    private static func compressionQualities(startingAt preferredQuality: CGFloat) -> [CGFloat] {
        let initialQuality = min(max(preferredQuality, minimumQuality), 1)
        var qualities = [initialQuality]
        var currentQuality = initialQuality

        while currentQuality > minimumQuality {
            let nextQuality = max(minimumQuality, currentQuality - 0.1)
            guard nextQuality < currentQuality else {
                break
            }
            qualities.append(nextQuality)
            currentQuality = nextQuality
        }

        return qualities
    }

    private static func resize(_ image: UIImage, maxDimension: CGFloat) -> UIImage {
        let size = image.size
        let maxSide = max(size.width, size.height)

        guard maxSide > maxDimension else {
            return image
        }

        let scale = maxDimension / maxSide
        let newSize = CGSize(
            width: size.width * scale,
            height: size.height * scale
        )

        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        format.opaque = true

        let renderer = UIGraphicsImageRenderer(size: newSize, format: format)
        return renderer.image { _ in
            image.draw(in: CGRect(origin: .zero, size: newSize))
        }
    }

    /// The size in pixels as the image displays. A `CGImage` reports its raw buffer, so
    /// a photo rotated by orientation alone (left or right) has width and height
    /// swapped. `UIImage.size` already accounts for orientation.
    private static func pixelSize(for image: UIImage) -> PixelSize {
        if let cgImage = image.cgImage {
            let isSideways = switch image.imageOrientation {
            case .left, .right, .leftMirrored, .rightMirrored: true
            default: false
            }

            return PixelSize(
                width: isSideways ? cgImage.height : cgImage.width,
                height: isSideways ? cgImage.width : cgImage.height
            )
        }

        return PixelSize(
            width: max(Int((image.size.width * image.scale).rounded()), 1),
            height: max(Int((image.size.height * image.scale).rounded()), 1)
        )
    }
}
