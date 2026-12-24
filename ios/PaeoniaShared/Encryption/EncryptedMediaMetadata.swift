import Foundation
import ImageIO
import UniformTypeIdentifiers

/// The only part of the private descriptor returned to a renderer or an export writer.
package nonisolated struct EncryptedMediaMetadata: Codable, Equatable, Sendable {
    package let mimeType: String
    package let fileExtension: String
    package var width: Int?
    package var height: Int?
    package var durationMs: Int?

    package init(
        mimeType: String,
        fileExtension: String,
        width: Int? = nil,
        height: Int? = nil,
        durationMs: Int? = nil
    ) {
        self.mimeType = mimeType
        self.fileExtension = fileExtension
        self.width = width
        self.height = height
        self.durationMs = durationMs
    }

    package func validate(for item: MediaFileIdentity, length: Int) throws {
        let maximum = try item.byteLimit()
        guard length > 0, length <= maximum else { throw ContentProtectionError.malformed }
        switch item.mediaType {
        case "image":
            try validateStillOrGIF(for: item, length: length)
        case "video":
            try validateVideo(for: item)
        case "voice":
            guard width == nil, height == nil, mimeType == "audio/mp4", fileExtension == "m4a",
                  let durationMs, (1...61_000).contains(durationMs) else { throw ContentProtectionError.malformed }
        case "drawing_payload":
            guard width == nil, height == nil, durationMs == nil, mimeType == "application/octet-stream",
                  fileExtension == "pkdrawing" else { throw ContentProtectionError.malformed }
        default:
            throw ContentProtectionError.malformed
        }
    }

    private func validateStillOrGIF(for item: MediaFileIdentity, length: Int) throws {
        try validateDimensions(maxSide: 8_192, maxArea: 24_000_000)
        guard durationMs == nil, imageType != nil,
              mimeType != "image/gif" || (item.purpose == "thread_media" && length <= 8_000_000) else {
            throw ContentProtectionError.malformed
        }
    }

    static func videoDurationLimitMs(for item: MediaFileIdentity) -> Int {
        item.purpose == "story_photo" ? 60_000 : 180_000
    }

    private func validateVideo(for item: MediaFileIdentity) throws {
        try validateDimensions(maxSide: 4_096, maxArea: 8_847_360)
        let maximum = Self.videoDurationLimitMs(for: item)
        guard mimeType == "video/mp4", fileExtension == "mp4", let durationMs, (1...maximum).contains(durationMs)
        else { throw ContentProtectionError.malformed }
    }

    private var imageType: UTType? {
        switch (mimeType, fileExtension) {
        case ("image/jpeg", "jpg"): .jpeg
        case ("image/png", "png"): .png
        case ("image/heic", "heic"): .heic
        case ("image/heif", "heif"): .heif
        case ("image/webp", "webp"): .webP
        case ("image/gif", "gif"): .gif
        default: nil
        }
    }

    private func validateDimensions(maxSide: Int, maxArea: Int) throws {
        guard let width, let height, (1...maxSide).contains(width), (1...maxSide).contains(height),
              width * height <= maxArea else { throw ContentProtectionError.malformed }
    }

    /// Check bounded headers before handing authenticated bytes from another device to a decoder.
    /// PencilKit has no file signature. Its reader checks the drawing and the stroke/point limits.
    func validateContents(_ bytes: Data, for item: MediaFileIdentity) throws {
        switch item.mediaType {
        case "image":
            try validateImage(bytes)
        case "voice", "video":
            let boxSize = bytes.prefix(4).reduce(0) { ($0 << 8) | Int($1) }
            guard (16...256).contains(boxSize), boxSize <= bytes.count,
                  bytes.dropFirst(4).prefix(4).elementsEqual("ftyp".utf8) else {
                throw ContentProtectionError.malformed
            }
        case "drawing_payload":
            guard !bytes.isEmpty else { throw ContentProtectionError.malformed }
        default:
            throw ContentProtectionError.malformed
        }
    }

    /// The most animation a phone decodes for its partner. The chat asks before it accepts a GIF, since
    /// one that is over this can never be sealed.
    package static func canDecode(frames: Int, width: Int, height: Int) -> Bool {
        frames <= 512 && width * height * frames <= 100_000_000
    }

    private func validateImage(_ bytes: Data) throws {
        guard let imageType,
              let source = CGImageSourceCreateWithData(bytes as CFData, nil),
              CGImageSourceGetType(source) == imageType.identifier as CFString,
              CGImageSourceGetStatus(source) == .statusComplete else { throw ContentProtectionError.malformed }
        let frames = CGImageSourceGetCount(source)
        guard let width, let height, frames > 0, imageType == .gif || frames == 1,
              Self.canDecode(frames: frames, width: width, height: height) else {
            throw ContentProtectionError.malformed
        }
        for index in 0..<frames {
            guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
                  let pixelsWide = properties[kCGImagePropertyPixelWidth] as? Int,
                  let pixelsHigh = properties[kCGImagePropertyPixelHeight] as? Int else {
                throw ContentProtectionError.malformed
            }
            let rotated = (5...8).contains(properties[kCGImagePropertyOrientation] as? Int ?? 1)
            guard (rotated ? pixelsHigh : pixelsWide) == width, (rotated ? pixelsWide : pixelsHigh) == height else {
                throw ContentProtectionError.malformed
            }
        }
    }
}
