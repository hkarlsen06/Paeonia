import ImageIO
import PencilKit
import SwiftUI
import UniformTypeIdentifiers

/// Makes the photo or video a story shares from the composer's media and the edits. The words
/// and the drawing are drawn by the same view the editor shows (`StoryEditsOverlay`), so the
/// result matches the screen.
enum StoryRender {
    /// The longest side of an edited photo. The viewer never decodes a story photo bigger, and
    /// the upload makes it smaller still (`ImageCompressor`).
    static let maxPhotoSide = StoryPhotoView.maxPixelSize

    /// Throws when the photo can't be read or the video can't be made again. `directory` is the
    /// composer's, where a video's new file goes.
    static func render(
        _ media: StoryComposerModel.Media, edits: StoryEdits, into directory: URL
    ) async throws -> StoryPostMedia {
        switch media {
        case .photoOnItsWay: throw StoryRenderError.unreadable
        case let .photo(data, _): .photo(try await photo(data, edits: edits))
        case let .video(video): .video(try await self.video(video, edits: edits, into: directory))
        }
    }

    /// The drawing on a clear picture of the frame. The canvas is always light, so its colors
    /// render as drawn.
    static func drawingImage(_ drawing: PKDrawing, size: CGSize, scale: CGFloat) -> UIImage? {
        guard !drawing.strokes.isEmpty, size.width > 0, size.height > 0 else { return nil }
        var image: UIImage?
        UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
            image = drawing.image(from: CGRect(origin: .zero, size: size), scale: scale)
        }
        return image
    }

    private static func photo(_ data: Data, edits: StoryEdits) async throws -> Data {
        guard let picture = await croppedPhoto(data, crop: edits.crop, maxSide: maxPhotoSide) else {
            throw StoryRenderError.unreadable
        }
        let overlay = try overlay(edits, pixelSize: CGSize(width: picture.width, height: picture.height))
        guard let jpeg = await jpeg(picture, overlay: overlay) else { throw StoryRenderError.unreadable }
        return jpeg
    }

    /// Only the sound off copies the picture as it is. Anything drawn or cropped makes the video
    /// again from its original, so it is encoded once more instead of twice.
    private static func video(
        _ video: StoryComposerModel.Video, edits: StoryEdits, into directory: URL
    ) async throws -> PreparedVideo {
        if edits.crop == nil, !edits.hasOverlay {
            return try await VideoPreparation.removingAudio(
                from: video.prepared, into: directory, ticket: video.source.ticket
            )
        }
        let frame = edits.frameSize
        let longSide = CGFloat(VideoTranscoder.maxLongSide)
        let scale = longSide / max(frame.width, frame.height, 1)
        let overlay = try overlay(edits, pixelSize: CGSize(width: frame.width * scale, height: frame.height * scale))
        return try await VideoPreparation.prepare(
            source: video.source.fileURL, into: directory, cap: .oneMinute, ticket: video.source.ticket,
            keepsSource: .always,
            edits: VideoEdits(crop: edits.crop, overlay: overlay, removesAudio: edits.isMuted)
        )
    }

    /// The words and the drawing at `pixelSize`, laid out at the frame's size on screen so they
    /// wrap and sit as the editor shows them. Nil when there are none. Throws rather than share
    /// the media without them.
    static func overlay(_ edits: StoryEdits, pixelSize: CGSize) throws -> CGImage? {
        guard edits.hasOverlay else { return nil }
        guard edits.frameSize.width > 0 else { throw StoryRenderError.unreadable }
        let scale = pixelSize.width / edits.frameSize.width
        let content = StoryEditsOverlay(
            edits: edits, drawingImage: drawingImage(edits.drawing, size: edits.frameSize, scale: scale)
        ) { item in
            StoryTextLabel(item: item, frameWidth: edits.frameSize.width)
        }
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(edits.frameSize)
        renderer.scale = scale
        renderer.isOpaque = false
        guard let image = renderer.cgImage else { throw StoryRenderError.unreadable }
        return image
    }

    /// The kept part of the photo, upright, its long side at most `maxSide`. A crop decodes more
    /// of the photo, so the kept part still has that many pixels.
    @concurrent
    private static func croppedPhoto(_ data: Data, crop: CGRect?, maxSide: Int) async -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int
        else { return nil }
        let kept = crop ?? StoryEditorLayout.whole
        let longSide = CGFloat(max(width, height))
        // The long side is the same either way the photo is turned, and so is the share the crop keeps of it.
        let isSideways = (properties[kCGImagePropertyOrientation] as? UInt32 ?? 1) >= 5
        let keptLong = isSideways
            ? max(kept.width * CGFloat(height), kept.height * CGFloat(width))
            : max(kept.width * CGFloat(width), kept.height * CGFloat(height))
        guard keptLong > 0 else { return nil }
        let decodeSide = min(longSide, (CGFloat(maxSide) * longSide / keptLong).rounded(.up))
        guard let upright = MemoryImageDecoding.downsampledImage(data, maxPixelSize: Int(decodeSide)) else {
            return nil
        }
        guard crop != nil else { return upright }
        let bounds = CGRect(x: 0, y: 0, width: upright.width, height: upright.height)
        let rect = CGRect(
            x: kept.minX * bounds.width, y: kept.minY * bounds.height,
            width: kept.width * bounds.width, height: kept.height * bounds.height
        ).integral.intersection(bounds)
        return upright.cropping(to: rect)
    }

    @concurrent
    private static func jpeg(_ picture: CGImage, overlay: CGImage?) async -> Data? {
        let space = picture.colorSpace.flatMap { $0.model == .rgb ? $0 : nil }
            ?? CGColorSpace(name: CGColorSpace.sRGB)
        guard let space,
              let context = CGContext(
                  data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                  space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
              )
        else { return nil }
        let bounds = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        context.draw(picture, in: bounds)
        if let overlay {
            context.draw(overlay, in: bounds)
        }
        guard let image = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            destination, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary
        )
        guard CGImageDestinationFinalize(destination) else { return nil }
        return output as Data
    }
}

nonisolated enum StoryRenderError: Error {
    case unreadable
}
