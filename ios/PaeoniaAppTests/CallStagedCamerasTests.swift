import CoreGraphics
import Foundation
import Testing
@testable import PaeoniaApp

/// The person's own stage turns on the tap, while the second camera is still starting.
@MainActor
struct CallStagedCamerasTests {
    /// The front camera sends on the first lane and the plan has just asked for both, the back camera main.
    private static func flippedToBoth(backSends: Bool) -> CallSession {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        var plan = CallCameraPlan.off
        plan.mode = .bothCameras
        let lenses = CallByLane<CallCameraLens?>(first: .front, second: backSends ? .back : nil)
        session.localCameras = CallLocalCameras(
            plan: plan,
            sending: CallCameraSending(
                lanes: CallByLane { CallOwnLane(planned: $0 == .first ? .front : .back, sending: lenses[$0]) },
                main: .back, isPaused: false, isCropped: true),
            lenses: lenses, planned: CallByLane(first: .front, second: .back))
        return session
    }

    @Test func theStageOpensBothCamerasBeforeTheBackOneSends() {
        let session = Self.flippedToBoth(backSends: false)

        #expect(!session.localCameras.sending.sendsBoth)
        #expect(session.arrangement(of: .local) == .inset(main: .local(.second), inset: .local(.first)))
        #expect(session.localCameras.isStarting(.second))
        #expect(!session.localCameras.isStarting(.first))
    }

    @Test func theSlideStartsOnTheTapAndNotAgainAtTheFirstFrame() {
        let alone = CallStageCameras(CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now)))
        let asked = CallStageCameras(Self.flippedToBoth(backSends: false))
        let sending = CallStageCameras(Self.flippedToBoth(backSends: true))

        #expect(alone.pairs != asked.pairs)
        #expect(asked.pairs == sending.pairs)
        #expect(!sending.own.isStarting(.second))
    }

    @Test func theStripIsAskedNextToOwnMainPictureFromTheTap() {
        var session = Self.flippedToBoth(backSends: false)
        session.partnerIsTurned = true

        #expect(session.bothMainRatio == 3.0 / 4, "the stage already draws this phone's pair, not the turned partner's")
    }

    @Test func ownPicturesTakeThePlannedShapeBeforeTheirFramesHaveIt() {
        var session = Self.flippedToBoth(backSends: true)
        // The front camera's last frames are still the uncut 9:16 of the camera alone.
        session.localAspectRatios = CallByLane(first: 9.0 / 16, second: nil)

        let inset = session.layoutAspectRatio(of: .local(.first), sideways: false)

        #expect(inset == session.localCameras.plan.crop(of: .front)?.aspectRatio(sideways: false))
        #expect(session.layoutAspectRatio(of: .local(.second), sideways: false) == 3.0 / 4)
    }
}

/// The camera that sends alone keeps its shape until the second one sends.
struct CallCarriedOutPlanTests {
    private static let both: CallCameraPlan = {
        var plan = CallCameraPlan.off
        plan.mode = .bothCameras
        return plan
    }()

    @Test func theFrontCameraStaysUncutWhileTheBackOneStarts() {
        let carried = Self.both.carriedOut(by: CallByLane(first: .front, second: nil))

        #expect(carried.crop(of: .front) == nil)
        #expect(!carried.cropsPictures)
    }

    @Test func bothCamerasTakeTheirCropsWithTheSecondOnesFirstFrame() {
        let carried = Self.both.carriedOut(by: CallByLane(first: .front, second: .back))

        #expect(carried == Self.both)
        #expect(carried.cropsPictures)
    }
}

/// The partner's stage turns on their `camera` message, and a camera of theirs that starts is covered until its
/// first frame, whichever of the two comes first.
@MainActor
struct CallPartnerCamerasHeardTests {
    private static let both = CallCameraSending(states: CallByLane(repeating: .on), main: .second, isCropped: true)

    /// The partner sends their front camera, which shows here.
    private static func oneCamera() -> CallSession {
        var session = CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now))
        session.hearPartnerCameras(.oneCamera(.on))
        session.partnerFrameShown(on: .first)
        return session
    }

    /// This phone sends both cameras beside the partner's one.
    private static func sendingBoth() -> CallSession {
        var session = oneCamera()
        var plan = CallCameraPlan.off
        plan.mode = .bothCameras
        session.localCameras = CallLocalCameras(
            plan: plan, sending: CallCameraSending(states: CallByLane(repeating: .on), main: .second),
            lenses: CallByLane(first: .front, second: .back), planned: CallByLane(first: .front, second: .back))
        return session
    }

    @Test func theSlideStartsOnTheMessageAndNotAgainAtTheFirstFrame() {
        var session = Self.oneCamera()
        let before = CallStageCameras(session)

        session.hearPartnerCameras(Self.both)
        let heard = CallStageCameras(session)
        session.partnerFrameShown(on: .second)

        #expect(before.pairs != heard.pairs && before.pairs.own == heard.pairs.own)
        #expect(heard.pairs == CallStageCameras(session).pairs)
    }

    @Test func aLaneThatStartsIsCoveredUntilItsFirstFrame() {
        var session = Self.oneCamera()

        session.hearPartnerCameras(Self.both)

        #expect(session.partnerPictures.second.isStarting)
        #expect(!session.partnerPictures.first.isStarting)
        #expect(session.partnerCamerasShowingFrames.states == CallCameraSending.oneCamera(.on).states)
        #expect(session.partnerCamerasShowingFrames.main == .first)

        session.partnerFrameShown(on: .second)

        #expect(!session.partnerPictures.second.isStarting)
        #expect(session.partnerCamerasShowingFrames == Self.both)
    }

    @Test func aRepeatedMessageKeepsTheCoverUntilTheFrame() {
        var session = Self.oneCamera()
        session.hearPartnerCameras(Self.both)

        var swapped = Self.both
        swapped.main = .first
        session.hearPartnerCameras(swapped)

        #expect(session.partnerPictures.second.isStarting)
    }

    @Test func aStoppedLaneIsNotStarting() {
        var session = Self.oneCamera()
        session.hearPartnerCameras(Self.both)

        session.hearPartnerCameras(.oneCamera(.on))

        #expect(!session.partnerPictures.second.isStarting)
    }

    /// The closing picture keeps the last run's frame for its motion, which is no picture of the new run.
    @Test func aQuickReopenIsCoveredUntilTheNewRunsFrame() {
        var session = Self.oneCamera()
        session.hearPartnerCameras(Self.both)
        session.partnerFrameShown(on: .second)
        session.hearPartnerCameras(.oneCamera(.on))

        session.hearPartnerCameras(Self.both)

        #expect(session.partnerPictures.second.isStarting)
    }

    /// The partner's `both` message comes before their `camera` message, which waits for their second
    /// camera's first frame. This phone gives way at once, and its stage slides once, with the partner's.
    @Test func onePhonesPairGivingWayToTheOthersSlidesBothInOneMotion() {
        var session = Self.sendingBoth()
        let before = CallStageCameras(session)

        session.ownPairGivingWay = session.localCameras
        session.localCameras = CallLocalCameras()
        let gaveWay = CallStageCameras(session)
        session.hearPartnerCameras(Self.both)

        let after = CallStageCameras(session)
        #expect(before.pairs == gaveWay.pairs)
        #expect(gaveWay.pairs == .init(own: true, partner: false) && after.pairs == .init(own: false, partner: true))
        #expect(session.ownPairGivingWay == nil)
    }

    /// The call screen's place pill and photo read the session as the stage draws it.
    @Test func aPairGivingWayStillShowsAsAPairUntilThePartnersArrives() {
        var session = Self.sendingBoth()
        session.ownPairGivingWay = session.localCameras
        session.localCameras = CallLocalCameras()

        #expect(session.shownLocalCameras.sendsBoth)
        #expect(session.arrangement(of: .local) == .inset(main: .local(.second), inset: .local(.first)))
    }
}

/// A phone's second camera slides in from beyond the screen's nearer end along its longer side.
@MainActor
struct CallTileSlideTests {
    private static let phone = CGSize(width: 402, height: 874)

    @Test func ownBackCameraComesUpFromBelowTheBottomEdge() {
        let back = CGRect(x: 0, y: 338, width: 402, height: 536)

        let offset = CallTileSlide.offset(of: back, beside: back, in: Self.phone)

        #expect(offset == CGSize(width: 0, height: 874 - 338))
        #expect(back.offsetBy(dx: 0, dy: offset.height).minY == Self.phone.height)
    }

    @Test func thePartnersBackCameraComesDownFromAboveTheTopEdge() {
        let back = CGRect(x: 0, y: 0, width: 402, height: 536)

        let offset = CallTileSlide.offset(of: back, beside: back, in: Self.phone)

        #expect(back.offsetBy(dx: 0, dy: offset.height).maxY == 0)
        #expect(offset.width == 0)
    }

    /// After a swap the front camera is the inset, high in its corner, and still leaves the way its main
    /// picture lies, below Robin's face.
    @Test func anInsetLeavesTheWayItsMainPictureLies() {
        let main = CGRect(x: 0, y: 338, width: 402, height: 536)
        let inset = CGRect(x: 21, y: 353, width: 110, height: 100)

        let offset = CallTileSlide.offset(of: inset, beside: main, in: Self.phone)

        #expect(offset == CGSize(width: 0, height: 874 - 353))
    }

    @Test func aWideStageSlidesFromTheSideThePictureSitsOn() {
        let stage = CGSize(width: 1_366, height: 1_024)
        let left = CGRect(x: 0, y: 0, width: 768, height: 1_024)

        #expect(CallTileSlide.offset(of: left, beside: left, in: stage) == CGSize(width: -768, height: 0))
        let right = CGRect(x: 776, y: 0, width: 590, height: 1_024)
        #expect(CallTileSlide.offset(of: right, beside: right, in: stage) == CGSize(width: 590, height: 0))
    }
}

/// The partner's frames cut to this screen's strip can come before their `camera` message.
struct CallEarlyCutTests {
    private static let slide = CallEarlyCut.slide, deadline = CallEarlyCut.deadline

    @Test func cutFramesBeforeTheMessageWaitUntilItsSlideHasMadeRoom() {
        var cut = CallEarlyCut()
        let shows1 = cut.frame(isCut: false, at: 0)
        #expect(shows1)

        let shows2 = cut.frame(isCut: true, at: 1)
        #expect(!shows2)
        cut.layOut(inStrip: true, at: 1.15)
        let shows3 = cut.frame(isCut: true, at: 1.2)
        #expect(!shows3)
        #expect(cut.release == 1.15 + Self.slide)
        let shows4 = cut.frame(isCut: true, at: 1.15 + Self.slide)
        #expect(shows4)
        #expect(cut.release == nil)
    }

    @Test func cutFramesAfterTheMessageWaitOnlyForWhatIsLeftOfTheSlide() {
        var cut = CallEarlyCut()
        _ = cut.frame(isCut: false, at: 0)
        cut.layOut(inStrip: true, at: 1)

        let shows5 = cut.frame(isCut: true, at: 1.1)
        #expect(!shows5)
        let shows6 = cut.frame(isCut: true, at: 1 + Self.slide)
        #expect(shows6)
        let shows7 = cut.frame(isCut: true, at: 5)
        #expect(shows7, "a cut frame shows at once once one has")
    }

    @Test func withNoMessageCutFramesShowAfterTheDeadline() {
        var cut = CallEarlyCut()
        _ = cut.frame(isCut: false, at: 0)

        let shows8 = cut.frame(isCut: true, at: 1)
        #expect(!shows8)
        #expect(cut.release == 1 + Self.deadline)
        let shows9 = cut.frame(isCut: true, at: 1.3)
        #expect(!shows9)
        let shows10 = cut.frame(isCut: true, at: 1 + Self.deadline)
        #expect(shows10)
    }

    @Test func stillCutFramesAfterTheStageLeavesTheStripKeepShowing() {
        var cut = CallEarlyCut()
        cut.layOut(inStrip: true, at: 0)
        _ = cut.frame(isCut: true, at: 1)

        cut.layOut(inStrip: false, at: 2)
        let shows11 = cut.frame(isCut: true, at: 2.1)
        #expect(shows11)
        let shows12 = cut.frame(isCut: false, at: 2.2)
        #expect(shows12)
    }

    /// This person flipped to both cameras, so the stage pressed Robin's lone camera into the strip at the tap,
    /// before Robin's cut frames came.
    @Test func cutFramesForALaneTheStageAlreadySlidIntoTheStripWaitOnlyForTheSlide() {
        var cut = CallEarlyCut()
        _ = cut.frame(isCut: false, at: 0)
        cut.layOut(inStrip: true, at: 1)

        let shows13 = cut.frame(isCut: true, at: 1 + Self.slide + 0.01)
        #expect(shows13)
    }

    @Test func theHoldArmsAgainForEachChange() {
        var cut = CallEarlyCut()
        cut.layOut(inStrip: true, at: 0)
        _ = cut.frame(isCut: true, at: 0.5)
        cut.layOut(inStrip: false, at: 1)
        _ = cut.frame(isCut: false, at: 1.1)

        let shows14 = cut.frame(isCut: true, at: 2)
        #expect(!shows14)
        cut.layOut(inStrip: true, at: 2.1)
        #expect(cut.release == 2.1 + Self.slide)
    }

    @Test func aNewRunHoldsNothingFromTheRunBefore() {
        var cut = CallEarlyCut()
        _ = cut.frame(isCut: false, at: 0)
        _ = cut.frame(isCut: true, at: 1)

        cut.forget()

        #expect(cut.release == nil)
    }

    @Test func aFrameIsCutWhenItHasTheStripsShape() {
        #expect(CallEarlyCut.isCut(CGSize(width: 1_220, height: 1_000), to: 1.22))
        #expect(!CallEarlyCut.isCut(CGSize(width: 1_080, height: 1_920), to: 1.22))
        #expect(!CallEarlyCut.isCut(CGSize(width: 1_220, height: 1_000), to: nil))
    }

    /// A camera shown small sends 640x480 uncut, which on an iPad whose strip is about 4:3 has the strip's shape.
    @Test func aStripInACamerasOwnShapeSaysNothingAboutACut() {
        #expect(!CallEarlyCut.isCut(CGSize(width: 640, height: 480), to: 1.33))
    }
}
