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

    @Test func theSpinStartsOnTheTapAndNotAgainAtTheFirstFrame() {
        let alone = CallStageCameras(CallSession(id: UUID(), direction: .outgoing, phase: .active(since: .now)))
        let asked = CallStageCameras(Self.flippedToBoth(backSends: false))
        let sending = CallStageCameras(Self.flippedToBoth(backSends: true))

        #expect(alone.changesOwn(to: asked, reducesMotion: false))
        #expect(!asked.changesOwn(to: sending, reducesMotion: false))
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

    @Test func theTurnStartsOnTheMessageAndNotAgainAtTheFirstFrame() {
        var session = Self.oneCamera()
        let before = CallStageCameras(session)

        session.hearPartnerCameras(Self.both)
        let heard = CallStageCameras(session)
        session.partnerFrameShown(on: .second)

        #expect(before.turning(to: heard) == [.partner])
        #expect(heard.turning(to: CallStageCameras(session)).isEmpty)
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
    /// camera's first frame. This phone gives way at once, and its stage turns once, with the partner's.
    @Test func onePhonesPairGivingWayToTheOthersTurnsBothInOneMotion() {
        var session = Self.sendingBoth()
        let before = CallStageCameras(session)

        session.ownPairGivingWay = session.localCameras
        session.localCameras = CallLocalCameras()
        let gaveWay = CallStageCameras(session)
        session.hearPartnerCameras(Self.both)

        #expect(before.turning(to: gaveWay).isEmpty)
        #expect(gaveWay.turning(to: CallStageCameras(session)) == [.local, .partner])
        #expect(session.ownPairGivingWay == nil)
    }
}
