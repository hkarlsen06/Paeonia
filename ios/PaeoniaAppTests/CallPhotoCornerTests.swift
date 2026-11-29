import AVFoundation
import CoreImage
@preconcurrency import LiveKitWebRTC
import SwiftUI
import Testing
import UIKit
@testable import PaeoniaApp

/// The person's own camera lands in the photo and its Live clip where the call screen showed it.
struct CallPhotoCornerTests {
    private static let partnerSize = CGSize(width: 360, height: 640)
    private static let ownSize = CGSize(width: 90, height: 160)
    private static let corners = [
        CallPreviewCorner(vertical: .top, horizontal: .leading),
        CallPreviewCorner(vertical: .top, horizontal: .trailing),
        CallPreviewCorner(vertical: .bottom, horizontal: .leading),
        CallPreviewCorner(vertical: .bottom, horizontal: .trailing),
    ]

    @Test(arguments: corners)
    func thePhotoPutsTheOwnCameraInTheScreensCorner(corner: CallPreviewCorner) throws {
        let photo = CallPhoto.compose(
            partner: try Self.solid(.red, Self.partnerSize), own: try Self.solid(.blue, Self.ownSize), corner: corner
        )
        let image = try #require(photo.cgImage)

        #expect(try Self.isBlue(image, at: Self.spot(corner)))
        #expect(try !Self.isBlue(image, at: Self.spot(Self.opposite(of: corner))))
    }

    @Test(arguments: corners)
    func theLiveClipPutsTheOwnCameraInTheScreensCorner(corner: CallPreviewCorner) async throws {
        let partner = try (0..<15).map { try Self.frame(.red, Self.partnerSize, at: Double($0) / 15) }
        let own = try Self.frame(.blue, Self.ownSize, at: 0)
        let clip = try #require(await CallMotion.make(
            partner: CallMotion.Side(frames: partner, isMirrored: false),
            own: CallMotion.Side(frames: [own], isMirrored: false),
            corner: corner,
            sound: nil
        ))
        defer { try? FileManager.default.removeItem(at: clip.fileURL) }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip.fileURL))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(value: 1, timescale: 2)).image

        #expect(try Self.isBlue(image, at: Self.spot(corner)))
        #expect(try !Self.isBlue(image, at: Self.spot(Self.opposite(of: corner))))
    }

    /// Inside where the own picture goes in `corner`, as a share of the photo's width and height.
    private static func spot(_ corner: CallPreviewCorner) -> CGPoint {
        CGPoint(x: corner.horizontal == .leading ? 0.12 : 0.88, y: corner.vertical == .top ? 0.1 : 0.9)
    }

    private static func opposite(of corner: CallPreviewCorner) -> CallPreviewCorner {
        CallPreviewCorner(
            vertical: corner.vertical == .top ? .bottom : .top,
            horizontal: corner.horizontal == .leading ? .trailing : .leading
        )
    }

    private static func solid(_ color: UIColor, _ size: CGSize) throws -> CGImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let image = UIGraphicsImageRenderer(size: size, format: format).image { context in
            color.setFill()
            context.fill(CGRect(origin: .zero, size: size))
        }
        return try #require(image.cgImage)
    }

    private static func frame(
        _ color: UIColor, _ size: CGSize, at time: TimeInterval
    ) throws -> CallFrameHistory.Frame {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, Int(size.width), Int(size.height), kCVPixelFormatType_32BGRA, attributes, &buffer)
        let pixels = try #require(buffer)
        CIContext().render(CIImage(cgImage: try solid(color, size)), to: pixels)
        return CallFrameHistory.Frame(time: time, buffer: pixels, rotation: ._0)
    }

    /// Whether the pixel at `share` of the image's size, from its top left, is mostly blue.
    private static func isBlue(_ image: CGImage, at share: CGPoint) throws -> Bool {
        var pixel = [UInt8](repeating: 0, count: 4)
        let context = try #require(CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        let x = share.x * CGFloat(image.width)
        let fromBottom = (1 - share.y) * CGFloat(image.height)
        let whole = CGRect(x: -x, y: -fromBottom, width: CGFloat(image.width), height: CGFloat(image.height))
        context.draw(image, in: whole)
        return pixel[2] > 128 && pixel[0] < 128
    }
}
