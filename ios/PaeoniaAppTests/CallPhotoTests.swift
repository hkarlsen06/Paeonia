import AVFoundation
import CoreImage
@preconcurrency import LiveKitWebRTC
import SwiftUI
import Testing
import UIKit
@testable import PaeoniaApp

/// A call photo and its Live clip are the call screen's stage as the person arranged it, in one shape,
/// with plum where no video is. Each video is a solid color, so a pixel says which video it shows.
struct CallPhotoTests {
    struct Arrangement: Sendable {
        let corner: CallPreviewCorner
        var isSideways = false
    }

    private static let arrangements = [
        Arrangement(corner: CallPreviewCorner(vertical: .top, horizontal: .leading)),
        Arrangement(corner: CallPreviewCorner(vertical: .top, horizontal: .trailing)),
        Arrangement(corner: CallPreviewCorner(vertical: .bottom, horizontal: .leading)),
        Arrangement(corner: CallPreviewCorner(vertical: .bottom, horizontal: .trailing)),
        Arrangement(corner: .initial, isSideways: true),
    ]

    @Test(arguments: [false, true])
    func theStillAndTheClipHaveOneShape(isSideways: Bool) async throws {
        let layout = try Self.layout(main: .partner, previews: [.local], arrangement: Arrangement(
            corner: .initial, isSideways: isSideways))

        for shot in try await Self.shots(of: layout, [.partner: .red, .local: .blue]) {
            let shape = CGFloat(shot.width) / CGFloat(shot.height)
            #expect(abs(shape - (isSideways ? 16 / 9 : 9 / 16)) < 0.01)
        }
    }

    @Test(arguments: arrangements)
    func aFittedSharedScreenWithBothCamerasShowsEachWhereTheLayoutPutsIt(arrangement: Arrangement) async throws {
        let layout = try Self.layout(main: .partnerScreen, previews: [.partner, .local], arrangement: arrangement)
        let colors: [CallVideoSource: UIColor] = [.partnerScreen: .green, .partner: .red, .local: .blue]

        for shot in try await Self.shots(of: layout, colors) {
            for (source, color) in colors {
                #expect(Self.shows(color, in: shot, at: Self.middle(of: source, in: layout)), "\(source)")
            }
        }
        for source in [CallVideoSource.partner, .local] {
            let spot = Self.middle(of: source, in: layout)
            #expect((spot.y < 0.5) == (arrangement.corner.vertical == .top), "\(source) vertical")
            #expect((spot.x < 0.5) == (arrangement.corner.horizontal == .leading), "\(source) horizontal")
        }
    }

    @Test(arguments: arrangements)
    func thePreviewsStartLevelWithTheSharedScreen(arrangement: Arrangement) throws {
        let layout = try Self.layout(main: .partnerScreen, previews: [.partner, .local], arrangement: arrangement)
        let screen = try #require(layout.tiles.first { $0.source == .partnerScreen }?.frame)
        let stack = layout.tiles.filter { $0.source != .partnerScreen }.map(\.frame).reduce(CGRect.null) {
            $0.union($1)
        }

        if arrangement.corner.vertical == .top {
            #expect(abs(stack.minY - screen.minY) < 0.5)
        } else {
            #expect(abs(stack.maxY - screen.maxY) < 0.5)
        }
    }

    @Test
    func plumShowsWhereNoVideoIs() async throws {
        let layout = try Self.layout(
            main: .partnerScreen, previews: [.partner, .local], arrangement: Arrangement(corner: .initial))
        let spot = try #require(Self.spotNoVideoCovers(in: layout))

        for shot in try await Self.shots(of: layout, [.partnerScreen: .green, .partner: .red, .local: .blue]) {
            #expect(Self.shows(.paeoniaBackgroundPrimary, in: shot, at: spot))
        }
    }

    @Test(arguments: arrangements)
    func aPlainCameraCallFillsThePhotoWithThePartnerAndPutsTheOwnCameraInTheCorner(
        arrangement: Arrangement
    ) async throws {
        let layout = try Self.layout(main: .partner, previews: [.local], arrangement: arrangement)
        let own = Self.middle(of: .local, in: layout)
        let opposite = CGPoint(x: 1 - own.x, y: 1 - own.y)

        for shot in try await Self.shots(of: layout, [.partner: .red, .local: .blue]) {
            #expect(Self.shows(.blue, in: shot, at: own))
            #expect(Self.shows(.red, in: shot, at: opposite))
            #expect(Self.shows(.red, in: shot, at: CGPoint(x: 0.5, y: 0.5)))
        }
    }

    @Test
    func aPartnerCameraHeldTheOtherWayShowsWholeWithPlumAround() async throws {
        let layout = try Self.layout(
            main: .partner, previews: [], arrangement: Arrangement(corner: .initial), partnerAspectRatio: 16 / 9)

        for shot in try await Self.shots(of: layout, [.partner: .red]) {
            #expect(Self.shows(.red, in: shot, at: CGPoint(x: 0.5, y: 0.5)))
            #expect(Self.shows(.paeoniaBackgroundPrimary, in: shot, at: CGPoint(x: 0.5, y: 0.05)))
            #expect(Self.shows(.paeoniaBackgroundPrimary, in: shot, at: CGPoint(x: 0.5, y: 0.95)))
        }
    }

    @Test
    func noPhotoWhileNoVideoHasAPicture() {
        let session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))

        #expect(CallPhotoLayout(
            stage: CallStage(main: .partner, previews: []), session: session, corner: .initial, turn: .none,
            screen: Self.screen) == nil)
    }

    @Test
    func aWideScreenThatIsNotTurnedTakesAWidePhoto() throws {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = .oneCamera(.on)
        session.partnerPictures.first.aspectRatio = 16 / 9
        let layout = try #require(CallPhotoLayout(
            stage: CallStage(main: .partner, previews: []), session: session, corner: .initial, turn: .none,
            screen: CGSize(width: 1_194, height: 834)))

        #expect(abs(layout.size.width / layout.size.height - 16.0 / 9) < 0.001)
        #expect(layout.size.height == 834)
    }

    private static let screen = CGSize(width: 393, height: 852)

    private static func layout(
        main: CallVideoSource, previews: [CallVideoSource], arrangement: Arrangement,
        partnerAspectRatio: CGFloat? = nil
    ) throws -> CallPhotoLayout {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.camera.isOn = true
        session.partnerCameras = .oneCamera(.on)
        // The partner holds their phone the way this person holds theirs.
        session.partnerPictures.first.aspectRatio = partnerAspectRatio ?? (arrangement.isSideways ? 16 / 9 : 9 / 16)
        session.isPartnerSharingScreen = true
        session.partnerScreenAspectRatio = 9 / 19.5
        return try #require(CallPhotoLayout(
            stage: CallStage(main: main, previews: previews), session: session, corner: arrangement.corner,
            turn: arrangement.isSideways ? .left : .none, screen: screen))
    }

    /// The still, then a frame from the middle of the clip, both from the same videos.
    private static func shots(of layout: CallPhotoLayout, _ colors: [CallVideoSource: UIColor]) async throws
        -> [CGImage]
    {
        let still = try #require(CallPhoto.image(
            layout: layout, images: try colors.mapValues { try solid($0, CGSize(width: 360, height: 640)) }, scale: 3
        )?.cgImage)
        let sides = try colors.mapValues { color in
            CallMotion.Side(
                frames: try (0..<15).map { try frame(color, CGSize(width: 360, height: 640), at: Double($0) / 15) },
                isMirrored: false)
        }
        let clip = try #require(
            await CallMotion.make(layout: layout, sides: sides, moment: 0...(14.0 / 15), sound: nil))
        defer { try? FileManager.default.removeItem(at: clip.fileURL) }
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: clip.fileURL))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let middle = try await generator.image(at: CMTime(value: 1, timescale: 2)).image
        return [still, middle]
    }

    /// The middle of `source`'s place, as a share of the photo's width and height from its top left.
    private static func middle(of source: CallVideoSource, in layout: CallPhotoLayout) -> CGPoint {
        let frame = layout.tiles.first { $0.source == source }?.frame ?? .zero
        return CGPoint(x: frame.midX / layout.size.width, y: frame.midY / layout.size.height)
    }

    /// A spot clear of every video, with room around it, or nil when the videos leave none.
    private static func spotNoVideoCovers(in layout: CallPhotoLayout) -> CGPoint? {
        let spots = stride(from: 0.04, through: 0.96, by: 0.04).flatMap { y in
            stride(from: 0.04, through: 0.96, by: 0.04).map { CGPoint(x: $0, y: y) }
        }
        return spots.first { spot in
            let point = CGPoint(x: spot.x * layout.size.width, y: spot.y * layout.size.height)
            return !layout.tiles.contains { $0.frame.insetBy(dx: -8, dy: -8).contains(point) }
        }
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

    /// Whether the pixel at `share` of the image's size, from its top left, is close to `color`.
    private static func shows(_ color: UIColor, in image: CGImage, at share: CGPoint) -> Bool {
        var pixel = [UInt8](repeating: 0, count: 4)
        guard let context = CGContext(
            data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return false }
        let x = share.x * CGFloat(image.width)
        let fromBottom = (1 - share.y) * CGFloat(image.height)
        context.draw(
            image, in: CGRect(x: -x, y: -fromBottom, width: CGFloat(image.width), height: CGFloat(image.height)))
        var red: CGFloat = 0
        var green: CGFloat = 0
        var blue: CGFloat = 0
        color.getRed(&red, green: &green, blue: &blue, alpha: nil)
        // Video compression moves a color a little.
        return zip(pixel, [red, green, blue]).allSatisfy { abs(CGFloat($0) - $1 * 255) < 30 }
    }
}
