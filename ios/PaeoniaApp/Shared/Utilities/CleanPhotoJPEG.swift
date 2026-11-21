import Foundation
import ImageIO
import UniformTypeIdentifiers

/// A photo ready to upload: upright, at most `maxPixelSize` on its long side, and a fresh JPEG
/// made from the pixels only, so the camera, the time and the location never leave the phone.
/// Guess my spot and the photo widget both send photos this way.
nonisolated struct CleanPhoto: Equatable, Sendable {
    let jpeg: Data
    let width: Int
    let height: Int
}

nonisolated enum CleanPhotoJPEG {
    static let maxPixelSize = 2_048
    static let maxBytes = 4_000_000
    private static let qualities: [Double] = [0.82, 0.72, 0.6, 0.5]

    /// Nil when the data is not a photo ImageIO can read.
    static func make(from data: Data) -> CleanPhoto? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) > 0 else {
            return nil
        }
        return make(from: source)
    }

    /// Off the main actor: decoding and encoding a large photo takes a moment.
    @concurrent
    static func makeAsync(from data: Data) async -> CleanPhoto? {
        make(from: data)
    }

    static func make(from source: CGImageSource) -> CleanPhoto? {
        guard let image = uprightImage(from: source), let jpeg = cleanJPEG(image) else { return nil }
        return CleanPhoto(jpeg: jpeg, width: image.width, height: image.height)
    }

    /// The photo upright and at most `maxPixelSize` on its long side.
    private static func uprightImage(from source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    /// A JPEG of the pixels with nothing else: no EXIF, TIFF, GPS or maker notes.
    /// The quality steps down until it fits `maxBytes`.
    private static func cleanJPEG(_ image: CGImage) -> Data? {
        for quality in qualities {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(
                output as CFMutableData,
                UTType.jpeg.identifier as CFString,
                1,
                nil
            ) else { return nil }
            let options: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
            CGImageDestinationAddImage(destination, image, options as CFDictionary)
            guard CGImageDestinationFinalize(destination) else { return nil }
            if output.length <= maxBytes || quality == qualities.last {
                return output as Data
            }
        }
        return nil
    }
}
