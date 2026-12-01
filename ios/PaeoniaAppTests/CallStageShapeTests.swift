import CoreGraphics
import Foundation
import SwiftUI
import Testing
@testable import PaeoniaApp

@MainActor
struct CallStageShapeTests {
    private static func session(_ ratio: CGFloat?) -> CallSession {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        session.partnerPictures = CallByLane(repeating: CallPicture(aspectRatio: ratio))
        return session
    }

    @Test func aFirstFrameIsNotAChangeOfShape() {
        let waiting = CallStageCameras(Self.session(nil)), arrived = CallStageCameras(Self.session(1))

        #expect(!waiting.changesShape(to: arrived))
    }

    @Test func underReduceMotionTheStageKeepsTheOldShapesUntilTheFadeIsOutOfSight() {
        let fade = CallStageFade()
        var faded: (() -> Void)?
        fade.follow(Self.session(3.0 / 4), reducesMotion: true) { faded = $0 }
        fade.follow(Self.session(1), reducesMotion: true) { faded = $0 }

        #expect(fade.shown(Self.session(1), reducesMotion: true).partnerPictures.first.aspectRatio == 3.0 / 4)
        faded?()
        #expect(fade.shown(Self.session(1), reducesMotion: true).partnerPictures.first.aspectRatio == 1)
    }

    @Test func withoutReduceMotionTheStageDrawsANewShapeAtOnce() {
        let fade = CallStageFade()
        fade.follow(Self.session(3.0 / 4), reducesMotion: false) { _ in Issue.record("faded") }
        fade.follow(Self.session(1), reducesMotion: false) { _ in Issue.record("faded") }

        #expect(fade.shown(Self.session(1), reducesMotion: false).partnerPictures.first.aspectRatio == 1)
    }
}

struct CallCamerasShownTests {
    private static func session(partner: CallCameraSending, own: CallCameraMode?) -> CallSession {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = partner
        if let own {
            session.camera = CallCameraChoice(isOn: true, mode: own)
            let lanes = CallByLane<CallCameraState> { $0 == .first || own.isBoth ? .on : .off }
            session.localCameras.sending = CallCameraSending(states: lanes, main: .first)
        }
        return session
    }

    @Test func theCamerasThatFillTheScreenAreLargeAndAPreviewIsSmall() {
        let order = CallStageOrder()
        let oneEach = Self.session(partner: .oneCamera(.on), own: .single(.front))
        #expect(order.camerasShown(in: oneEach) == CallCamerasShown(partner: .large, own: .small))
        var swapped = order
        swapped.bringForward(.local, in: oneEach)
        #expect(swapped.camerasShown(in: oneEach) == CallCamerasShown(partner: .small, own: .large))
    }

    @Test func aSplitScreenShowsBothPhonesCamerasLarge() {
        let split = Self.session(partner: .oneCamera(.on), own: .both(main: .back))
        var order = CallStageOrder()
        #expect(order.camerasShown(in: split) == CallCamerasShown(partner: .large, own: .large))
        order.bringForward(.local, in: Self.session(partner: .oneCamera(.on), own: .single(.front)))
        #expect(order.camerasShown(in: split) == CallCamerasShown(partner: .large, own: .large))
    }

    /// Robin's camera is off, so this person's own camera is the only video, in a preview over Robin's face.
    @Test func aTapOnTheOwnPreviewFillsTheScreenWithItWhileThePartnersCameraIsOff() {
        let alone = Self.session(partner: .off, own: .both(main: .back))
        var order = CallStageOrder()
        #expect(order.stage(for: alone) == CallStage(main: nil, previews: [.local]))

        order.bringForward(.local, in: alone)
        #expect(order.stage(for: alone) == CallStage(main: .local, previews: [.partner]))
        #expect(order.camerasShown(in: alone).own == .large)

        order.bringForward(.partner, in: alone)
        #expect(order.stage(for: alone) == CallStage(main: nil, previews: [.local]))
    }

    @Test func thePartnersCameraIsLargeBeforeItTurnsOnWhereItWouldFillTheScreen() {
        let waiting = Self.session(partner: .off, own: .single(.front))
        #expect(CallStageOrder().camerasShown(in: waiting).partner == .large)
    }
}

@MainActor
struct CallStripShapeTests {
    private static let phone = CGSize(width: 402, height: 874)
    private static let turnedPhone = CGSize(width: 874, height: 402)
    private static let tall = CallCameraCrop.main.aspectRatio(sideways: false)
    private static let wide = CallCameraCrop.main.aspectRatio(sideways: true)

    private static func frames(on screen: CGSize, main: CGFloat) -> [CGRect] {
        CallTileArrangement.line([.whole(main), .fill], in: CGRect(origin: .zero, size: screen))
    }

    @Test func aPhoneAsksForTheStripFaceTimeGivesIt() {
        let ratio = CallTileArrangement.stripShape(onScreen: Self.phone, mainRatio: Self.tall)

        #expect(abs(ratio - 1.22) < 0.02)
    }

    @Test func theStripIsWhatTheTallPictureLeavesOfTheScreen() {
        let frames = Self.frames(on: Self.phone, main: Self.tall)

        #expect(frames[0].width == 402 && frames[0].minY == 0)
        #expect(abs(frames[0].height - 536) < 0.01)
        #expect(frames[1].maxY == 874 && frames[1].width == 402)
        #expect(frames[1].minY - frames[0].maxY == CallTileArrangement.gap)
    }

    /// FaceTime's own screenshots: both upright, both on their sides, and a turned screen over an upright sender.
    @Test(arguments: [(false, false), (true, true)])
    func twoPicturesOfPhonesHeldTheSameWayFillTheScreenEdgeToEdge(isTurned: Bool, senderIsTurned: Bool) {
        let screen = isTurned ? Self.turnedPhone : Self.phone
        let frames = Self.frames(on: screen, main: senderIsTurned ? Self.wide : Self.tall)
        let (main, strip) = (frames[0], frames[1])

        if isTurned {
            #expect(main.minX == 0 && strip.maxX == 874 && main.height == 402 && strip.height == 402)
            #expect(abs(strip.width / strip.height - 0.82) < 0.01)
        } else {
            #expect(main.minY == 0 && strip.maxY == 874 && main.width == 402 && strip.width == 402)
            #expect(abs(strip.width / strip.height - 1.22) < 0.01)
        }
        #expect(abs((isTurned ? strip.minX - main.maxX : strip.minY - main.maxY) - CallTileArrangement.gap) < 0.001)
    }

    @Test(arguments: [(true, false), (false, true)])
    func twoPicturesOfPhonesHeldOtherWaysStopAtASquareAndSitCenteredWithMargins(isTurned: Bool, senderIsTurned: Bool) {
        let screen = isTurned ? Self.turnedPhone : Self.phone
        let frames = Self.frames(on: screen, main: senderIsTurned ? Self.wide : Self.tall)
        let (main, strip) = (frames[0], frames[1])
        let ends = isTurned
            ? (main.minX, 874 - strip.maxX, 402 - main.height, 402 - strip.height)
            : (main.minY, 874 - strip.maxY, 402 - main.width, 402 - strip.width)

        #expect(abs(strip.width - strip.height) < 0.001)
        #expect(strip.width == 402 && ends.0 > 50 && abs(ends.0 - ends.1) < 0.001)
        #expect(ends.2 == 0 && ends.3 == 0)
    }

    @Test func aScreenAsksForWhateverItsSizeLeaves() {
        let tablet = CallTileArrangement.stripShape(onScreen: CGSize(width: 820, height: 1_180), mainRatio: Self.tall)
        let wide = CallTileArrangement.stripShape(onScreen: CGSize(width: 1_366, height: 1_024), mainRatio: Self.tall)

        let phone = CallTileArrangement.stripShape(onScreen: Self.phone, mainRatio: Self.tall)
        #expect(CallStripShape.allowed.contains(tablet) && tablet > phone)
        #expect(CallStripShape.allowed.contains(wide) && wide < 1)
        #expect(CallTileArrangement.stripShape(onScreen: .zero, mainRatio: Self.tall) == CallStripShape.fallback)
    }

    @Test func theAskedShapeFollowsTheSendersHold() {
        #expect(CallTileArrangement.stripShape(onScreen: Self.phone, mainRatio: Self.tall) > 1.2)
        #expect(CallTileArrangement.stripShape(onScreen: Self.phone, mainRatio: Self.wide) == 1)
        #expect(CallTileArrangement.stripShape(onScreen: Self.turnedPhone, mainRatio: Self.tall) == 1)
        #expect(CallTileArrangement.stripShape(onScreen: Self.turnedPhone, mainRatio: Self.wide) < 0.85)
    }

    @Test func aWindowTallerThanBothPicturesCanFillStopsTheOtherAtASquareInTheMiddle() {
        let window = CGRect(x: 0, y: 0, width: 320, height: 1_180)
        let frames = CallTileArrangement.line([.whole(3.0 / 4), .fill], in: window)
        let strip = frames[1]

        #expect(strip.width == 320 && strip.height == 320)
        #expect(abs(frames[0].minY - (1_180 - strip.maxY)) < 0.001)
        #expect(CallTileArrangement.stripShape(onScreen: window.size, mainRatio: Self.tall) == 1)
    }

    @Test func aNearlySquareWindowLaysTheStripOutInTheWidestShapeItCanBeCutTo() {
        let window = CGRect(x: 0, y: 0, width: 600, height: 700)
        let strip = CallTileArrangement.line([.whole(3.0 / 4), .fill], in: window)[1]

        #expect(abs(strip.width / strip.height - CallStripShape.allowed.upperBound) < 0.001)
        #expect(strip.maxY <= window.maxY && strip.minX >= 0 && strip.maxX <= 600)
        #expect(
            CallTileArrangement.stripShape(onScreen: window.size, mainRatio: Self.tall)
                == CallStripShape.allowed.upperBound)
    }

    @Test func aPreviewKeepsBothPicturesWholeWhereAScreenFillsTheSecond() {
        let arrangement = CallTileArrangement.split(main: .partner(.first), other: .partner(.second))
        let ratios: [CallStageVideo: CGFloat] = [.partner(.first): 3.0 / 4, .partner(.second): 1.5]
        let preview = CGRect(x: 0, y: 0, width: 86, height: 185)
        let cells = arrangement.cells(
            in: preview, role: .preview, insetEdge: .leading, fills: { _ in true }, ratio: { ratios[$0] ?? 1 })
        let screen = arrangement.cells(
            in: CGRect(x: 0, y: 0, width: 402, height: 874), role: .split, insetEdge: .leading,
            fills: { _ in true }, ratio: { ratios[$0] ?? 1 })

        #expect(abs(cells[1].frame.width / cells[1].frame.height - 1.5) < 0.001)
        #expect(abs(cells[0].frame.width / cells[0].frame.height - 3.0 / 4) < 0.001)
        #expect(abs(screen[1].frame.width / screen[1].frame.height - 1.5) > 0.01)
    }

    @Test func aShapeIsSentToTheHundredthWithinWhatAPictureCanBeCutTo() {
        #expect(CallStripShape.sent(1.2237) == 1.22)
        #expect(CallStripShape.sent(0.1) == CallStripShape.allowed.lowerBound)
        #expect(CallStripShape.sent(.nan) == CallStripShape.fallback)
    }

    @Test(arguments: [(true, true), (true, false), (false, true)])
    func aCutPictureFillsTheRoomOnAScreenAndKeepsItsShapeOnAPhotoCanvas(isCropped: Bool, onScreen: Bool) {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = CallCameraSending(
            states: CallByLane(first: .on, second: .off), main: .first, isCropped: isCropped)
        session.shownCrops.partner = CallByLane(repeating: isCropped)
        let video = CallStageVideo.partner(.first)
        let fillsRoom = session.fillsRoom(stripsFill: onScreen)

        #expect(session.isCrop(video) == isCropped)
        let fills = onScreen || !isCropped
        #expect(fillsRoom(video) == fills)
        let want = CallTileArrangement.whole(video)
            .want(fills: fillsRoom) { session.layoutAspectRatio(of: $0, sideways: false) }
        #expect((want == .fill) == fills)
    }

    @Test func theMainPictureOfBothCamerasIsWideOnlyWhileThatPhoneIsOnItsSide() {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        let main = CallStageVideo.partner(.second)

        #expect(session.layoutAspectRatio(of: main, sideways: false) == 3.0 / 4)
        session.partnerIsTurned = true
        #expect(session.layoutAspectRatio(of: main, sideways: false) == 4.0 / 3)
        session.stripShape = 0.82
        #expect(session.layoutAspectRatio(of: .partner(.first), sideways: false) == 0.82)
    }

    @Test func theStripIsAskedNextToTheMainPictureOfWhicheverPhoneSendsBoth() {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.isTurned = true
        #expect(session.bothMainRatio == 3.0 / 4, "nobody sends both yet, so the partner's upright")
        session.localCameras.sending = CallCameraSending(states: CallByLane(repeating: .on), main: .first)
        #expect(session.bothMainRatio == 4.0 / 3)
        session.partnerCameras = CallCameraSending(states: CallByLane(repeating: .on), main: .first)
        #expect(session.bothMainRatio == 3.0 / 4)
    }

    @Test(arguments: [false, true])
    func theStageNeverDrawsBothPhonesPairsAtOnce(partnerSendsBoth: Bool) {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.localCameras.sending = CallCameraSending(
            states: CallByLane(repeating: .on), main: .second)
        session.partnerCameras = partnerSendsBoth
            ? CallCameraSending(states: CallByLane(repeating: .on), main: .first)
            : .oneCamera(.on)

        if partnerSendsBoth {
            #expect(session.arrangement(of: .local) == .whole(.local(.second)))
            #expect(session.arrangement(of: .partner).isSplit)
            #expect(!session.shownLocalCameras.sendsBoth)
        } else {
            #expect(session.arrangement(of: .local) == .inset(main: .local(.second), inset: .local(.first)))
            #expect(session.shownLocalCameras == session.localCameras.sending)
        }
    }

    /// After this phone stops sending both, the partner's lone camera is cut to the strip until they hear it.
    @Test func thePartnersCutCameraTakesItsUncutShapeOnceThisPhoneDrawsNoPair() {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = CallCameraSending(
            states: CallByLane(first: .on, second: .off), main: .first, isCropped: true)
        session.shownCrops.partner = CallByLane(repeating: true)
        session.partnerPictures.first.aspectRatio = 1.22
        let video = CallStageVideo.partner(.first)

        #expect(session.isUncutting(video))
        #expect(session.layoutAspectRatio(of: video, sideways: false) == 9.0 / 16)
        session.localCameras.sending = CallCameraSending(states: CallByLane(repeating: .on), main: .second)
        #expect(!session.isUncutting(video), "while this phone sends both, the strip is the partner's shape")
    }

    @Test func anUncutPictureOfAnyShapeIsNotTakenForACut() {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.partnerCameras = .oneCamera(.on)
        session.partnerPictures.first.aspectRatio = 4.0 / 3

        #expect(!session.isCrop(.partner(.first)))
    }
}

struct CallDisplayCornerTests {
    private static let screen = CGRect(x: 0, y: 0, width: 402, height: 874)
    private static let display = CallDisplayCorner.radius(of: screen.size)

    @Test func aPhoneHasItsPublishedRadiusWhicheverWayItIsHeld() {
        #expect(CallDisplayCorner.radius(of: CGSize(width: 402, height: 874)) == 62)
        #expect(CallDisplayCorner.radius(of: CGSize(width: 874, height: 402)) == 62)
        #expect(CallDisplayCorner.radius(of: CGSize(width: 1_366, height: 1_024)) == 18)
    }

    @Test func theTwoTilesOfAnUprightScreenAreConcentricAtTheScreenAndSmallAtTheGap() {
        let top = CGRect(x: 0, y: 0, width: 402, height: 330)
        let bottom = CGRect(x: 0, y: 338, width: 402, height: 536)
        let small = CallTileArrangement.splitRadius
        let above = CallDisplayCorner.radii(of: top, in: Self.screen, display: Self.display, small: small)
        let below = CallDisplayCorner.radii(of: bottom, in: Self.screen, display: Self.display, small: small)

        #expect(above.topLeading == 62 && above.topTrailing == 62)
        #expect(above.bottomLeading == small && above.bottomTrailing == small)
        #expect(below.bottomLeading == 62 && below.bottomTrailing == 62)
        #expect(below.topLeading == small && below.topTrailing == small)
    }

    @Test func aCornerInsetFromTheScreenTakesTheDisplayRadiusLessTheInset() {
        let square = CGRect(x: 31, y: 0, width: 402, height: 402)
        let radii = CallDisplayCorner.radii(
            of: square, in: CGRect(x: 0, y: 0, width: 874, height: 402), display: 62, small: 16)

        #expect(radii.topLeading == 31 && radii.bottomLeading == 31)
        let moved = CallDisplayCorner.radii(
            of: square.offsetBy(dx: 10, dy: 0), in: CGRect(x: 0, y: 0, width: 874, height: 402), display: 62, small: 16)
        #expect(moved.topLeading == 21 && moved.bottomLeading == 21)
    }
}

struct CallCropFollowTests {
    private typealias Change = CallCropFollow.Change
    private static let strip = CallCameraCrop.strip(1.22)
    private static let cut = CGSize(width: 1_080, height: 1_440)
    private static let whole = CGSize(width: 1_080, height: 1_920)
    private static let stripCut = CGSize(width: 1_080, height: 886)

    @Test func aChangeWithNoFrameShowingAppliesAtOnce() {
        var follow = CallCropFollow()

        #expect(follow.request(.main, frameSize: .zero) == Change(old: nil, new: .main))
        #expect(follow.shown == .main)
    }

    @Test func uncutFramesTurnCutWithTheFirstFrameOfAnotherShape() {
        var follow = CallCropFollow()

        #expect(follow.request(Self.strip, frameSize: Self.whole) == nil)
        #expect(follow.frameShown(size: Self.whole) == nil)
        #expect(follow.shown == nil)
        #expect(follow.frameShown(size: Self.stripCut) == Change(old: nil, new: Self.strip))
        #expect(follow.shown == Self.strip)
    }

    @Test func cutFramesTurnUncutWithTheFirstFrameOfAnotherShape() {
        var follow = CallCropFollow()
        _ = follow.request(.main, frameSize: .zero)

        #expect(follow.request(nil, frameSize: Self.cut) == nil)
        #expect(follow.shown == .main)
        #expect(follow.frameShown(size: Self.cut) == nil)
        #expect(follow.frameShown(size: Self.whole) == Change(old: .main, new: nil))
        #expect(follow.shown == nil)
    }

    /// A tap on the inset swaps the main camera, so each lane goes from one cut to the other and stays cut.
    @Test func aSwapFromOneCutToAnotherChangesWithTheFirstFrameOfTheNewCut() {
        var follow = CallCropFollow()
        _ = follow.request(.main, frameSize: .zero)

        #expect(follow.request(Self.strip, frameSize: Self.cut) == nil)
        #expect(follow.frameShown(size: Self.cut) == nil)
        #expect(follow.shown == .main)
        #expect(follow.frameShown(size: Self.stripCut) == Change(old: .main, new: Self.strip))
        #expect(follow.shown == Self.strip)
    }

    /// A strip of another shape is a new cut too, such as the partner's after this screen turns.
    @Test func aNewStripIsAChangeOfCut() {
        var follow = CallCropFollow()
        _ = follow.request(.strip(4.0 / 3), frameSize: .zero)

        #expect(follow.request(Self.strip, frameSize: CGSize(width: 1_080, height: 810)) == nil)
        #expect(follow.frameShown(size: Self.stripCut) == Change(old: .strip(4.0 / 3), new: Self.strip))
    }

    /// The sender stalls after the swap, so no frame of the new cut comes. The next frame applies the cut once
    /// the wait is over and draws at its own framing, because it shows the same part of the camera as before.
    @Test func aCutWhoseFrameNeverComesAppliesAtTheNextFramesOwnScale() {
        var follow = CallCropFollow()
        _ = follow.request(.main, frameSize: .zero)
        _ = follow.request(Self.strip, frameSize: Self.cut)

        follow.waitIsOver()
        let change = follow.frameShown(size: Self.cut)

        #expect(change == Change(old: .main, new: Self.strip))
        let picture = CallReframe.Picture(shape: 0.75, showsWhole: true, isCut: true)
        let reframe = CallReframe(picture, picture, camera: 9.0 / 16)
        #expect(reframe.scale(in: CGSize(width: 402, height: 330)) == 1)
        #expect(follow.frameShown(size: Self.stripCut) == nil)
    }

    @Test func aSmallerFrameOfTheOldShapeKeepsWaiting() {
        var follow = CallCropFollow()
        _ = follow.request(.main, frameSize: .zero)
        _ = follow.request(nil, frameSize: Self.cut)

        #expect(follow.frameShown(size: CGSize(width: 540, height: 720)) == nil)
        #expect(follow.shown == .main)
    }

    @Test func aWaitThatIsOverAppliesWithTheNextFrameNotTheOneShowing() {
        var follow = CallCropFollow()
        _ = follow.request(.main, frameSize: .zero)
        _ = follow.request(nil, frameSize: Self.cut)

        follow.waitIsOver()
        #expect(follow.shown == .main)
        #expect(follow.frameShown(size: Self.cut) == Change(old: .main, new: nil))
        #expect(follow.shown == nil)
    }

    @Test func aChangeBackBeforeItAppliesCancelsTheWait() {
        var follow = CallCropFollow()
        _ = follow.request(.main, frameSize: .zero)
        _ = follow.request(Self.strip, frameSize: Self.cut)
        _ = follow.request(.main, frameSize: Self.cut)

        #expect(follow.intended == .main)
        #expect(follow.frameShown(size: Self.stripCut) == nil)
        #expect(follow.shown == .main)
    }
}
