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

        for shot in try await Self.shots(of: layout, [.partner(.first): .red, .local(.first): .blue]) {
            let shape = CGFloat(shot.width) / CGFloat(shot.height)
            #expect(abs(shape - (isSideways ? 16 / 9 : 9 / 16)) < 0.01)
        }
    }

    @Test(arguments: arrangements)
    func aFittedSharedScreenWithBothCamerasShowsEachWhereTheLayoutPutsIt(arrangement: Arrangement) async throws {
        let layout = try Self.layout(main: .partnerScreen, previews: [.partner, .local], arrangement: arrangement)
        let colors: [CallStageVideo: UIColor] = [.partnerScreen: .green, .partner(.first): .red, .local(.first): .blue]

        for shot in try await Self.shots(of: layout, colors) {
            for (video, color) in colors {
                #expect(Self.shows(color, in: shot, at: Self.middle(of: video, in: layout)), "\(video)")
            }
        }
        for video in [CallStageVideo.partner(.first), .local(.first)] {
            let spot = Self.middle(of: video, in: layout)
            #expect((spot.y < 0.5) == (arrangement.corner.vertical == .top), "\(video) vertical")
            #expect((spot.x < 0.5) == (arrangement.corner.horizontal == .leading), "\(video) horizontal")
        }
    }

    @Test(arguments: arrangements)
    func thePreviewsStartLevelWithTheSharedScreen(arrangement: Arrangement) throws {
        let layout = try Self.layout(main: .partnerScreen, previews: [.partner, .local], arrangement: arrangement)
        let screen = try #require(layout.tiles.first { $0.video == .partnerScreen }?.frame)
        let stack = layout.tiles.filter { $0.video != .partnerScreen }.map(\.frame).reduce(CGRect.null) {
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

        for shot in try await Self.shots(
            of: layout, [.partnerScreen: .green, .partner(.first): .red, .local(.first): .blue]
        ) {
            #expect(Self.shows(.paeoniaBackgroundPrimary, in: shot, at: spot))
        }
    }

    @Test(arguments: arrangements)
    func aPlainCameraCallFillsThePhotoWithThePartnerAndPutsTheOwnCameraInTheCorner(
        arrangement: Arrangement
    ) async throws {
        let layout = try Self.layout(main: .partner, previews: [.local], arrangement: arrangement)
        let own = Self.middle(of: .local(.first), in: layout)
        let opposite = CGPoint(x: 1 - own.x, y: 1 - own.y)

        for shot in try await Self.shots(of: layout, [.partner(.first): .red, .local(.first): .blue]) {
            #expect(Self.shows(.blue, in: shot, at: own))
            #expect(Self.shows(.red, in: shot, at: opposite))
            #expect(Self.shows(.red, in: shot, at: CGPoint(x: 0.5, y: 0.5)))
        }
    }

    @Test
    func aPartnerCameraHeldTheOtherWayShowsWholeWithPlumAround() async throws {
        let layout = try Self.layout(
            main: .partner, previews: [], arrangement: Arrangement(corner: .initial), partnerAspectRatio: 16 / 9)

        for shot in try await Self.shots(of: layout, [.partner(.first): .red]) {
            #expect(Self.shows(.red, in: shot, at: CGPoint(x: 0.5, y: 0.5)))
            #expect(Self.shows(.paeoniaBackgroundPrimary, in: shot, at: CGPoint(x: 0.5, y: 0.05)))
            #expect(Self.shows(.paeoniaBackgroundPrimary, in: shot, at: CGPoint(x: 0.5, y: 0.95)))
        }
    }

    @Test(arguments: [false, true])
    func aPartnerWithBothCamerasShowsEachWholeInItsShapeWithTheMainFirst(isSideways: Bool) async throws {
        let layout = try Self.layout(
            main: .partner, previews: [], arrangement: Arrangement(corner: .initial, isSideways: isSideways),
            configure: Self.partnerSendsBothCameras)
        let main = try #require(Self.frame(of: .partner(.second), in: layout))
        let other = try #require(Self.frame(of: .partner(.first), in: layout))
        let colors: [CallStageVideo: UIColor] = [.partner(.second): .red, .partner(.first): .green]

        #expect(abs(main.width / main.height - 3.0 / 4) < 0.01)
        #expect(abs(other.width / other.height - 4.0 / 3) < 0.01)
        if isSideways {
            #expect(main.maxX < other.minX)
        } else {
            #expect(main.maxY < other.minY)
        }
        let between = isSideways
            ? CGPoint(x: (main.maxX + other.minX) / 2 / layout.size.width, y: main.midY / layout.size.height)
            : CGPoint(x: main.midX / layout.size.width, y: (main.maxY + other.minY) / 2 / layout.size.height)
        for shot in try await Self.shots(of: layout, colors) {
            for (video, color) in colors {
                #expect(Self.shows(color, in: shot, at: Self.middle(of: video, in: layout)), "\(video)")
            }
            #expect(Self.shows(.paeoniaBackgroundPrimary, in: shot, at: between), "the gap between the cameras")
        }
    }

    @Test(arguments: [false, true])
    func aPartnerWithBothCamerasOnTheirSideShowsTheMainWideAndTheStripWholeBesideOrOverEachOther(
        isSideways: Bool
    ) throws {
        let layout = try Self.layout(
            main: .partner, previews: [], arrangement: Arrangement(corner: .initial, isSideways: isSideways)
        ) { session in
            Self.partnerSendsBothCameras(&session)
            session.partnerIsTurned = true
            session.partnerPictures = CallByLane(repeating: CallPicture(aspectRatio: 16.0 / 9))
            session.stripShape = 0.8
        }
        let main = try #require(Self.frame(of: .partner(.second), in: layout))
        let other = try #require(Self.frame(of: .partner(.first), in: layout))

        #expect(abs(main.width / main.height - 4.0 / 3) < 0.01)
        #expect(abs(other.width / other.height - 0.8) < 0.01)
        if isSideways {
            #expect(main.maxX < other.minX)
        } else {
            #expect(main.maxY < other.minY)
        }
    }

    /// The partner's lone camera beside this person's two shows the crop the call screen's strip shows, the
    /// shape this screen asked for, whichever way their phone sends its whole frames.
    @Test(arguments: [9.0 / 16, 16.0 / 9])
    func theLoneCameraBesideBothCamerasShowsTheStripsCrop(aspectRatio: CGFloat) throws {
        let layout = try Self.layout(
            main: .partner, second: .local, previews: [], arrangement: Arrangement(corner: .initial)
        ) { session in
            Self.localSendsBothCameras(&session)
            session.partnerPictures.first.aspectRatio = aspectRatio
            session.stripShape = 1.22
        }
        let lone = try #require(Self.frame(of: .partner(.first), in: layout))

        #expect(abs(lone.width / lone.height - 1.22) < 0.01)
    }

    /// On its side the call's buttons take the screen's bottom end, so this person's cameras take the other.
    @Test(arguments: [false, true])
    func aSenderWithBothCamerasShowsTheMainWholeWithTheOtherSmallInItsCorner(isSideways: Bool) async throws {
        let layout = try Self.layout(
            main: .partner, second: .local, previews: [],
            arrangement: Arrangement(corner: .initial, isSideways: isSideways), configure: Self.localSendsBothCameras)
        let main = try #require(Self.frame(of: .local(.second), in: layout))
        let inset = try #require(Self.frame(of: .local(.first), in: layout))
        let partner = try #require(Self.frame(of: .partner(.first), in: layout))
        let colors: [CallStageVideo: UIColor] = [.partner(.first): .red, .local(.second): .green, .local(.first): .blue]

        #expect(abs(main.width / main.height - 3.0 / 4) < 0.01)
        #expect(abs(partner.width / partner.height - 4.0 / 3) < 0.01)
        if isSideways {
            #expect(main.maxX <= partner.minX)
        } else {
            #expect(partner.maxY <= main.minY)
        }
        #expect(main.contains(inset))
        #expect(inset.width < main.width / 2)
        #expect(abs(inset.width / inset.height - 4.0 / 3) < 0.01)
        let clearOfInset = Self.share(of: main, in: layout, x: 0.75, y: 0.75)
        for shot in try await Self.shots(of: layout, colors) {
            #expect(Self.shows(.blue, in: shot, at: Self.middle(of: .local(.first), in: layout)))
            #expect(Self.shows(.green, in: shot, at: clearOfInset))
            #expect(Self.shows(.red, in: shot, at: Self.middle(of: .partner(.first), in: layout)))
        }
    }

    @Test
    func aCameraThatHasNoFrameYetIsLeftOutOfThePhoto() throws {
        let layout = try Self.layout(
            main: .partner, previews: [], arrangement: Arrangement(corner: .initial)
        ) { session in
            Self.partnerSendsBothCameras(&session)
            session.partnerPictures.first.aspectRatio = nil
        }

        #expect(layout.tiles.map(\.video) == [.partner(.second)])
    }

    @Test
    func aPartnerCameraThatStartsAgainIsLeftOutOfThePhotoUntilItsFirstFrame() throws {
        let layout = try Self.layout(
            main: .partner, previews: [], arrangement: Arrangement(corner: .initial)
        ) { session in
            Self.partnerSendsBothCameras(&session)
            session.partnerPictures.first.isStarting = true
        }

        #expect(layout.tiles.map(\.video) == [.partner(.second)])
    }

    @Test
    func theClosedTileBesideThePartnersLoneCameraIsLeftOutOfThePhoto() throws {
        let layout = try Self.layout(main: .partner, previews: [], arrangement: Arrangement(corner: .initial)) {
            $0.partnerPictures.second.aspectRatio = CallStripShape.fallback
        }

        #expect(layout.tiles.map(\.video) == [.partner(.first)])
    }

    @Test
    func anOwnCameraThatIsStillStartingIsLeftOutOfThePhoto() throws {
        let layout = try Self.layout(
            main: .partner, second: .local, previews: [], arrangement: Arrangement(corner: .initial)
        ) { session in
            Self.localSendsBothCameras(&session)
            session.localCameras.sending = .oneCamera(.on)
            session.localCameras.lenses.second = nil
            session.localCameras.planned = CallByLane(first: .front, second: .back)
        }
        let videos = layout.tiles.map(\.video)

        #expect(videos.contains(.local(.first)))
        #expect(!videos.contains(.local(.second)))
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
}

extension CallPhotoTests {
    private static let screen = CGSize(width: 393, height: 852)

    /// Each lane's whole frames while both cameras send from an upright phone.
    private static let bothCameras = CallByLane<CGFloat?>(repeating: 9.0 / 16)

    /// The partner sends both cameras, the one on the second lane main.
    private static func partnerSendsBothCameras(_ session: inout CallSession) {
        session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        session.partnerPictures = bothCameras.map { CallPicture(aspectRatio: $0) }
    }

    /// This person sends both cameras, the one on the second lane main, beside the partner's lone camera.
    private static func localSendsBothCameras(_ session: inout CallSession) {
        var plan = CallCameraPlan.off
        plan.mode = .both(main: .back)
        session.localCameras = CallLocalCameras(
            plan: plan, sending: CallCameraSending(states: CallByLane(repeating: .on), main: .second),
            lenses: CallByLane(first: .front, second: .back))
        session.localAspectRatios = bothCameras
    }

    /// `configure` changes the call before the photo is laid out, such as to send both cameras.
    private static func layout(
        main: CallVideoSource, second: CallVideoSource? = nil, previews: [CallVideoSource], arrangement: Arrangement,
        partnerAspectRatio: CGFloat? = nil, configure: (inout CallSession) -> Void = { _ in }
    ) throws -> CallPhotoLayout {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.camera.isOn = true
        session.partnerCameras = .oneCamera(.on)
        // The partner holds their phone the way this person holds theirs.
        session.partnerPictures.first.aspectRatio = partnerAspectRatio ?? (arrangement.isSideways ? 16 / 9 : 9 / 16)
        session.isPartnerSharingScreen = true
        session.partnerScreenAspectRatio = 9 / 19.5
        configure(&session)
        return try #require(CallPhotoLayout(
            stage: CallStage(main: main, second: second, previews: previews), session: session,
            corner: arrangement.corner,
            turn: arrangement.isSideways ? .left : .none, screen: screen))
    }

    /// The still, then a frame from the middle of the clip, both from the same videos.
    private static func shots(of layout: CallPhotoLayout, _ colors: [CallStageVideo: UIColor]) async throws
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

    /// The middle of `video`'s place, as a share of the photo's width and height from its top left.
    private static func middle(of video: CallStageVideo, in layout: CallPhotoLayout) -> CGPoint {
        share(of: frame(of: video, in: layout) ?? .zero, in: layout, x: 0.5, y: 0.5)
    }

    private static func frame(of video: CallStageVideo, in layout: CallPhotoLayout) -> CGRect? {
        layout.tiles.first { $0.video == video }?.frame
    }

    /// The point `x` and `y` of the way across `frame`, as a share of the photo.
    private static func share(of frame: CGRect, in layout: CallPhotoLayout, x: CGFloat, y: CGFloat) -> CGPoint {
        CGPoint(
            x: (frame.minX + frame.width * x) / layout.size.width,
            y: (frame.minY + frame.height * y) / layout.size.height)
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

    /// Pausing pre-shutter buffering drops frames before the shutter, and `beginCapture` / `endCapture`
    /// captures only the post-shutter window.
    @Test func pausedFrameHistoryRecordsOnlyDuringAnActiveCapture() throws {
        let history = CallFrameHistory(longerSide: 160)
        let buffer = try Self.frame(.red, CGSize(width: 160, height: 160), at: 1).buffer

        history.setRecordsBeforeShutter(false)
        history.add(buffer, rotation: ._0, at: 1.0)
        #expect(history.frames(from: 0, through: 2).isEmpty)

        history.beginCapture()
        history.add(buffer, rotation: ._0, at: 2.0)
        history.add(buffer, rotation: ._0, at: 2.2)
        #expect(history.frames(from: 1.9, through: 2.5).count == 2)

        history.endCapture()
        #expect(history.frames(from: 0, through: 5).isEmpty, "clears buffered frames once the shutter finishes")
    }
}
