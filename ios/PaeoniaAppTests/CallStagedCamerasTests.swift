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

    @Test func aFrameBeforeTheMessageShowsFromTheStart() {
        var session = Self.oneCamera()
        session.partnerFrameShown(on: .second)

        session.hearPartnerCameras(Self.both)

        #expect(!session.partnerPictures.second.isStarting)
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
}

/// A phone's second camera slides in from beyond the screen's nearer end along its longer side.
struct CallTileSlideTests {
    private static let phone = CGSize(width: 402, height: 874)

    @Test func ownBackCameraComesUpFromBelowTheBottomEdge() {
        let back = CGRect(x: 0, y: 338, width: 402, height: 536)

        let offset = CallTileSlide.offset(of: back, in: Self.phone)

        #expect(offset == CGSize(width: 0, height: 874 - 338))
        #expect(back.offsetBy(dx: 0, dy: offset.height).minY == Self.phone.height)
    }

    @Test func thePartnersBackCameraComesDownFromAboveTheTopEdge() {
        let back = CGRect(x: 0, y: 0, width: 402, height: 536)

        let offset = CallTileSlide.offset(of: back, in: Self.phone)

        #expect(back.offsetBy(dx: 0, dy: offset.height).maxY == 0)
        #expect(offset.width == 0)
    }

    @Test func aWideStageSlidesFromTheSideThePictureSitsOn() {
        let stage = CGSize(width: 1_366, height: 1_024)
        let left = CGRect(x: 0, y: 0, width: 768, height: 1_024)

        #expect(CallTileSlide.offset(of: left, in: stage) == CGSize(width: -768, height: 0))
        let right = CGRect(x: 776, y: 0, width: 590, height: 1_024)
        #expect(CallTileSlide.offset(of: right, in: stage) == CGSize(width: 590, height: 0))
    }
}
