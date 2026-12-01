import CoreGraphics
@preconcurrency import LiveKitWebRTC
import Testing
@testable import PaeoniaApp

struct CallCameraPlanTests {
    private static let cool = CallCameraConditions(
        canRunBoth: true, isSharingScreen: false, isSleepModeOn: false, heat: .normal, shownByPartner: .large,
        shownHere: .small, partnerSendsBoth: false)

    private static func plan(
        _ mode: CallCameraMode, isOn: Bool = true, _ change: (inout CallCameraConditions) -> Void = { _ in }
    ) -> CallCameraPlan {
        var conditions = cool
        change(&conditions)
        return CallCameraPolicy.plan(CallCameraChoice(isOn: isOn, mode: mode), conditions)
    }

    @Test func theCamerasCaptureSmallWhileThePartnerShowsThemSmallAndThePersonDoesNotShowThemBig() {
        #expect(!Self.plan(.single(.front)).capturesSmall, "a call starts large")
        let shownSmall = Self.plan(.single(.front)) { $0.shownByPartner = .small }
        #expect(shownSmall.capturesSmall)
        #expect(shownSmall.limits == CallVideoLimits(heat: .normal, shown: .small))
        let ownBig = Self.plan(.single(.front)) {
            $0.shownByPartner = .small
            $0.shownHere = .large
        }
        #expect(!ownBig.capturesSmall, "the person's own big picture stays sharp")
        #expect(ownBig.limits == CallVideoLimits(heat: .normal, shown: .large))
        let smallAnyway: [(inout CallCameraConditions) -> Void] = [
            { $0.isSharingScreen = true }, { $0.isSleepModeOn = true },
        ]
        for change in smallAnyway {
            #expect(Self.plan(.single(.front)) {
                $0.shownHere = .large
                change(&$0)
            }.capturesSmall, "a share and sleep mode capture small however either phone shows the camera")
        }
    }

    /// Restarting both cameras froze them for 1 to 4 s at each look at another app (CallStats, 2026-12-01).
    @Test func bothCamerasShownSmallKeepTheirFormatAndCropsAndSendLess() {
        let large = Self.plan(.both(main: .back))
        let small = Self.plan(.both(main: .back)) { $0.shownByPartner = .small }
        #expect(small.mode == .both(main: .back))
        #expect(!small.capturesSmall)
        for lens in [CallCameraLens.front, .back] {
            #expect(small.crop(of: lens) == large.crop(of: lens))
        }
        #expect(small.limits == CallVideoLimits(shown: .small), "a pair shown small sends what one camera would")
    }

    @Test func aShareOnlyPausesTheSecondCameraAndHeatOrSleepModeStopsIt() {
        let sharing = Self.plan(.both(main: .back)) { $0.isSharingScreen = true }
        #expect(sharing.holdsBoth)
        #expect(!sharing.capturesSmall, "the main camera keeps the pair's format, so it does not restart")
        #expect(!Self.plan(.both(main: .back)) { $0.heat = .warm }.holdsBoth)
        #expect(!Self.plan(.both(main: .back)) { $0.isSleepModeOn = true }.holdsBoth)
        #expect(!Self.plan(.both(main: .back), isOn: false).holdsBoth)
        #expect(!Self.plan(.both(main: .back)) {
            $0.isSharingScreen = true
            $0.heat = .warm
        }.holdsBoth)
        #expect(!Self.plan(.both(main: .back)) {
            $0.isSharingScreen = true
            $0.isSleepModeOn = true
        }.holdsBoth)
    }

    @Test func aCameraThatJoinsTheOtherSendsThePairsCropFromItsFirstFrame() {
        let plan = Self.plan(.both(main: .back))
        let crops = plan.crops(of: CallByLane(
            first: CallOwnLane(planned: .front, sending: .front), second: CallOwnLane(planned: .back, sending: nil)))
        #expect(crops.first == nil, "the camera that sends keeps its shape until the other's first frame")
        #expect(crops.second == .main)
    }

    @Test func bothCamerasRunOnlyOnACoolPhoneThatCanWithNoShareAndNoSleepMode() {
        #expect(Self.plan(.both(main: .front)).mode == .both(main: .front))
        #expect(Self.plan(.both(main: .front)).bothBlock == nil)
        let blocked: [(CallBothCamerasBlock, (inout CallCameraConditions) -> Void)] = [
            (.unsupported, { $0.canRunBoth = false }),
            (.sharingScreen, { $0.isSharingScreen = true }),
            (.sleepMode, { $0.isSleepModeOn = true }),
            (.heat, { $0.heat = .warm }),
            (.heat, { $0.heat = .hot }),
        ]
        for (block, change) in blocked {
            let plan = Self.plan(.both(main: .front), change)
            #expect(plan.mode == .single(.front), "the main camera keeps running alone")
            #expect(plan.bothBlock == block)
        }
    }

    @Test func aFailedPairRunsTheMainCameraAloneUntilItTriesAgain() {
        let failed = Self.plan(.both(main: .back)) { $0.hasPairFailed = true }
        #expect(failed.mode == .single(.back))
        #expect(failed.bothBlock == .pairFailed)
        #expect(!failed.holdsBoth)
    }

    @Test func theFirstBlockInTheListIsTheOneReported() {
        let plan = Self.plan(.both(main: .back)) {
            $0.isSleepModeOn = true
            $0.heat = .hot
            $0.isSharingScreen = true
        }
        #expect(plan.bothBlock == .sharingScreen)
    }

    @Test func bothCamerasComeBackWhenTheBlockLifts() {
        var choice = CallCameraChoice(isOn: true, mode: .single(.front))
        choice.flip()
        var conditions = Self.cool
        conditions.heat = .warm
        #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.back))
        conditions.heat = .normal
        #expect(CallCameraPolicy.plan(choice, conditions).mode == .both(main: .back))
    }

    @Test func theBlockIsReportedWhileOneCameraOrNoneRuns() {
        #expect(Self.plan(.single(.front)) { $0.heat = .warm }.bothBlock == .heat)
        let off = Self.plan(.both(main: .back), isOn: false) { $0.canRunBoth = false }
        #expect(off.mode == nil)
        #expect(off.bothBlock == .unsupported)
    }

    @Test func theBackCameraIsNeverAskedForAlone() {
        #expect(CallCameraChoice(isOn: true, mode: .single(.back)).mode == .both(main: .back))
        for isOn in [true, false] {
            let plan = Self.plan(.single(.back), isOn: isOn)
            #expect(plan.mode == (isOn ? .both(main: .back) : nil))
        }
    }

    @Test func theFlipGoesFromTheFrontCameraToBothAndFromBothBackToTheFrontCamera() {
        var choice = CallCameraChoice(isOn: true)
        choice.flip()
        #expect(choice.mode == .both(main: .back))
        choice.flip()
        #expect(choice.mode == .single(.front))
        choice.swapMain()
        #expect(choice.mode == .single(.front), "one camera has none to trade places with")
        choice.flip()
        choice.swapMain()
        #expect(choice.mode == .both(main: .front))
        choice.flip()
        #expect(choice.mode == .single(.front), "from both, whichever is main")
    }

    @Test func givingUpBothGoesToTheFrontCameraAloneWhicheverIsMainAndChangesNothingElse() {
        for main in [CallCameraLens.front, .back] {
            var choice = CallCameraChoice(isOn: true, mode: .both(main: main))
            choice.giveUpBoth()
            #expect(choice == CallCameraChoice(isOn: true, mode: .single(.front)))
        }
        var off = CallCameraChoice(isOn: false, mode: .bothCameras)
        off.giveUpBoth()
        #expect(off == CallCameraChoice(isOn: false, mode: .single(.front)))
        var front = CallCameraChoice(isOn: true)
        front.giveUpBoth()
        #expect(front == CallCameraChoice(isOn: true))
    }

    @Test func aBlockOrAPhoneThatCantRunBothFlipsBetweenTheFrontAndTheBackCameraAlone() {
        for block: (inout CallCameraConditions) -> Void in [{ $0.canRunBoth = false }, { $0.isSharingScreen = true }] {
            var conditions = Self.cool
            block(&conditions)
            var choice = CallCameraChoice(isOn: true)
            #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.front))
            choice.flip()
            #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.back))
            choice.flip()
            #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.front))
        }
    }

    @Test func swappingTheCamerasKeepsBothRunningWithTheOtherOneMain() {
        var choice = CallCameraChoice(isOn: true, mode: .bothCameras)
        choice.swapMain()
        #expect(Self.plan(choice.mode).mode == .both(main: .front))
    }

    @Test func bothCamerasSendTheMainWholeAndTheOtherAndALoneCameraTheStripOnlyForAPartnerWithBoth() {
        let both = Self.plan(.both(main: .back))
        #expect(both.crop(of: .back) == .main)
        #expect(both.crop(of: .front) == .strip(CallStripShape.fallback))
        #expect(Self.plan(.single(.front)).crop(of: .front) == nil)
        #expect(Self.plan(.single(.front)) { $0.partnerSendsBoth = true }.crop(of: .front)
            == .strip(CallStripShape.fallback))
    }

    @Test func theOtherPictureAndALoneCameraBesideTwoTakeTheStripThePartnersScreenAsked() {
        func asked(_ conditions: inout CallCameraConditions) { conditions.partnerStrip = 1.22 }
        let both = Self.plan(.both(main: .back), asked)
        #expect(both.crop(of: .back) == .main)
        #expect(both.crop(of: .front) == .strip(1.22))
        #expect(Self.plan(.single(.front)) { asked(&$0); $0.partnerSendsBoth = true }.crop(of: .front) == .strip(1.22))
    }

    @Test func thePlanSaysWhetherItsPicturesAreCutWithoutLookingAtTheirSize() {
        #expect(Self.plan(.both(main: .back)).cropsPictures)
        #expect(Self.plan(.single(.front)) { $0.partnerSendsBoth = true }.cropsPictures)
        #expect(!Self.plan(.single(.front)).cropsPictures)
        #expect(!Self.plan(.single(.front), isOn: false) { $0.partnerSendsBoth = true }.cropsPictures)
    }
}

struct CallCameraCropTests {
    /// A 1080p camera upright sends its frames on their side, turned a quarter (`CallHold`).
    @Test(arguments: [0, 90, 180, 270])
    func eachStripShowsItsShapeOnceTurnedInEvenPixelsInTheMiddle(degrees: Int) throws {
        let rotation = try #require(LKRTCVideoRotation(rawValue: degrees))
        for crop in [CallCameraCrop.strip(4 / 3), .strip(1.22), .strip(2.1), .strip(0.6), .strip(1)] {
            let window = crop.window(width: 1_920, height: 1_080, rotation: rotation)
            let turned = rotation == ._90 || rotation == ._270
            let shown = turned ? window.height / window.width : window.width / window.height
            #expect(abs(shown - crop.aspectRatio(sideways: false)) < 0.01, "\(crop) at \(degrees)")
            #expect(window.height == 1_080 || window.width == 1_920)
            #expect([window.minX, window.minY, window.width, window.height].allSatisfy { Int($0) % 2 == 0 })
            #expect(abs(window.midX - 960) <= 1)
        }
    }

    /// The main picture is the camera's own 4:3, tall while the phone is upright and wide on its side.
    @Test(arguments: [0, 90, 180, 270])
    func theMainPictureIsTheSensorsOwnShapeTurnedWithThePhone(degrees: Int) throws {
        let rotation = try #require(LKRTCVideoRotation(rawValue: degrees))
        let window = CallCameraCrop.main.window(width: 1_920, height: 1_080, rotation: rotation)
        let turned = rotation == ._90 || rotation == ._270
        let shown = turned ? window.height / window.width : window.width / window.height

        #expect(abs(window.width / window.height - 4.0 / 3) < 0.01)
        #expect(abs(shown - CallCameraCrop.main.aspectRatio(sideways: !turned)) < 0.01)
        #expect([window.minX, window.minY, window.width, window.height].allSatisfy { Int($0) % 2 == 0 })
    }
}

struct CallCameraLaneTests {
    private typealias Lanes = CallByLane<CallCameraLens?>

    @Test func aCameraTurnedOnTakesTheFirstLane() {
        #expect(Lanes(repeating: nil).assigning(.single(.back)) == Lanes(first: .back, second: nil))
    }

    @Test func bothFromOffPutTheMainCameraOnTheFirstLane() {
        #expect(Lanes(repeating: nil).assigning(.both(main: .back)) == Lanes(first: .back, second: .front))
    }

    @Test func turningBothOnPutsTheOtherCameraOnTheFreeLaneAndMovesNothing() {
        let lanes = Lanes(first: .front, second: nil)
        #expect(lanes.assigning(.both(main: .back)) == Lanes(first: .front, second: .back))
    }

    @Test func turningBothOffLeavesTheMainCameraOnItsLane() {
        let lanes = Lanes(first: .front, second: .back)
        #expect(lanes.assigning(.single(.back)) == Lanes(first: nil, second: .back))
        #expect(lanes.assigning(.single(.front)) == Lanes(first: .front, second: nil))
    }

    @Test func aFlipSwitchesTheCameraInsideItsLane() {
        #expect(Lanes(first: .front, second: nil).assigning(.single(.back)) == Lanes(first: .back, second: nil))
        #expect(Lanes(first: nil, second: .back).assigning(.single(.front)) == Lanes(first: nil, second: .front))
    }

    @Test func aFlipWithBothRunningMovesNothing() {
        let lanes = Lanes(first: .front, second: .back)
        #expect(lanes.assigning(.both(main: .front)) == lanes)
        #expect(lanes.assigning(.both(main: .back)) == lanes)
    }

    @Test func turningTheCameraOffEmptiesBothLanes() {
        #expect(Lanes(first: .front, second: .back).assigning(nil) == Lanes(repeating: nil))
    }
}

struct CallCameraSendingTests {
    @Test func aLaneSendsFromItsFirstFrameAndStaysMainUntilTheNewMainCameraSends() {
        let starting = CallCameraSending(
            lanes: CallByLane(
                first: CallOwnLane(planned: .front, sending: .front),
                second: CallOwnLane(planned: .back, sending: nil)),
            main: .back, isPaused: false)
        #expect(starting == CallCameraSending(states: CallByLane(first: .on, second: .off), main: .first))

        let started = CallCameraSending(
            lanes: CallByLane(
                first: CallOwnLane(planned: .front, sending: .front),
                second: CallOwnLane(planned: .back, sending: .back)),
            main: .back, isPaused: false)
        #expect(started == CallCameraSending(states: CallByLane(first: .on, second: .on), main: .second))
    }

    @Test func aLaneKeepsSendingThroughAFlip() {
        let flipping = CallCameraSending(
            lanes: CallByLane(first: CallOwnLane(), second: CallOwnLane(planned: .front, sending: .back)),
            main: .front, isPaused: false)
        #expect(flipping == CallCameraSending(states: CallByLane(first: .off, second: .on), main: .second))
    }

    @Test func aCameraIOSStoppedIsPausedOnlyOnLanesThatSend() {
        let paused = CallCameraSending(
            lanes: CallByLane(
                first: CallOwnLane(planned: .front, sending: .front), second: CallOwnLane(planned: .back)),
            main: .front, isPaused: true)
        #expect(paused.states == CallByLane(first: .paused, second: .off))
    }
}

/// A pair that fails on a phone that can run both tries again, so one bad start never costs the call
/// its second camera (CallStats on two phones, 2026-12-01).
struct CallPairTriesTests {
    @Test func aFailedPairTriesOnceOnItsOwnAndThenWaitsForThePerson() {
        var tries = CallPairTries(isSupported: true)

        let first = tries.failed(hasFormat: true)
        #expect(first && tries.hasFailed)
        tries.retry()
        #expect(!tries.hasFailed)
        let second = tries.failed(hasFormat: true)
        #expect(!second, "a second failure in a row waits for the person")
        tries.askedForBoth()
        #expect(!tries.hasFailed && tries.isSupported)
        let afterAsk = tries.failed(hasFormat: true)
        #expect(afterAsk, "the person's ask brings its own try")
    }

    @Test func aPairThatRanTriesOnItsOwnAgainAfterALaterFailure() {
        var tries = CallPairTries(isSupported: true)
        _ = tries.failed(hasFormat: true)
        tries.retry()
        tries.ran()
        let retries = tries.failed(hasFormat: true)

        #expect(retries)
    }

    @Test func onlyACameraWithNoFormatForAPairMakesThePhoneUnsupported() {
        var tries = CallPairTries(isSupported: true)

        let retries = tries.failed(hasFormat: false)
        #expect(!retries)
        tries.askedForBoth()
        #expect(!tries.isSupported)
    }
}

/// Turning the camera on, and a look at another app, each restarted the camera twice within
/// milliseconds (CallStats, 2026-12-01).
struct CallShownHereTests {
    private static func captures(_ choice: CallCameraChoice, _ here: CallShownHere) -> Bool {
        CallCameraPolicy.plan(choice, CallCameraConditions(
            canRunBoth: true, isSharingScreen: false, isSleepModeOn: false, heat: .normal, shownByPartner: .small,
            shownHere: here.size, partnerSendsBoth: false)).capturesSmall
    }

    @Test func turningTheCameraOnStartsItOnceWhileTheScreenSettlesItsSize() {
        var here = CallShownHere(isCameraOn: true, shown: .large)
        var choice = CallCameraChoice(isOn: true)
        choice.isOn = false
        here.cameraTurned(on: false)
        _ = here.show(.small)

        choice.isOn = true
        here.cameraTurned(on: true)
        let atTurnOn = Self.captures(choice, here)
        let settled = here.show(.large)
        #expect(!settled)
        #expect(atTurnOn == Self.captures(choice, here))
    }

    @Test func aSmallerSizeWaitsAndALargerOneAppliesAtOnce() {
        var here = CallShownHere(isCameraOn: true, shown: .large)
        _ = here.show(.small)
        #expect(here.size == .large && here.waitsToShrink)
        let shrank = here.shrink()
        #expect(shrank && here.size == .small)
        let grew = here.show(.large)
        #expect(grew && here.size == .large)

        _ = here.show(.small)
        _ = here.show(.large)
        let shrankAfterALookAway = here.shrink()
        #expect(!shrankAfterALookAway, "a quick look away is over before the wait")
    }
}
