import CoreGraphics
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
        #expect(shownSmall.limits == CallLensLimits(repeating: CallVideoLimits(heat: .normal, shown: .small)))
        let ownBig = Self.plan(.single(.front)) {
            $0.shownByPartner = .small
            $0.shownHere = .large
        }
        #expect(!ownBig.capturesSmall, "the person's own big picture stays sharp")
        #expect(ownBig.limits == CallLensLimits(repeating: CallVideoLimits(heat: .normal, shown: .large)))
        #expect(Self.plan(.single(.front)) {
            $0.shownHere = .large
            $0.isSleepModeOn = true
        }.capturesSmall, "sleep mode captures small however either phone shows the camera")
        #expect(Self.plan(.single(.front)) {
            $0.shownByPartner = .small
            $0.shownHere = .large
            $0.isSharingScreen = true
        }.capturesSmall, "a share ignores the person's own big picture")
        let partnerBigDuringShare = Self.plan(.single(.front)) { $0.isSharingScreen = true }
        #expect(!partnerBigDuringShare.capturesSmall, "the partner who makes the face their big video sees it sharp")
        #expect(
            partnerBigDuringShare.limits == CallLensLimits(repeating: CallVideoLimits(heat: .normal, shown: .large)))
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
        #expect(
            small.limits == CallLensLimits(repeating: CallVideoLimits(shown: .small)),
            "a pair shown small sends what one camera would")
    }

    @Test func dualCamerasStartAsymmetricAndStepDownProgressivelyWithHeatAndPartnerCap() {
        let normal = Self.plan(.both(main: .back))
        #expect(normal.limits.back.maxFramesPerSecond == 30 && normal.limits.back.scaleDown == 1)
        #expect(normal.limits.front.maxFramesPerSecond == 24 && normal.limits.front.scaleDown == 1)

        let fairFirst = Self.plan(.both(main: .back)) { $0.heat = .fair; $0.fairStep = .first }
        #expect(fairFirst.mode == .both(main: .back))
        #expect(fairFirst.limits.front.scaleDown == 1.5 && fairFirst.limits.front.maxFramesPerSecond == 24)
        #expect(fairFirst.limits.back.scaleDown == 1 && fairFirst.limits.back.maxFramesPerSecond == 30)

        let fairSecond = Self.plan(.both(main: .back)) { $0.heat = .fair; $0.fairStep = .second }
        #expect(fairSecond.limits.back.scaleDown == 1.5 && fairSecond.limits.back.maxFramesPerSecond == 24)

        let warm = Self.plan(.both(main: .back)) { $0.heat = .warm }
        #expect(warm.mode == .both(main: .back), "serious keeps dual cameras running while offering front off")
        #expect(warm.limits.back.maxFramesPerSecond == 20 && warm.limits.front.maxFramesPerSecond == 15)

        let loneFair = Self.plan(.single(.front)) { $0.heat = .fair }
        #expect(loneFair.limits.front.scaleDown == 1.5 && loneFair.limits.front.maxFramesPerSecond == 24)

        let partnerCapped = Self.plan(.single(.front)) { $0.partnerThermalCap = true }
        #expect(partnerCapped.limits.front == .partnerThermalCap)
    }

    @Test func aShareOnlyPausesTheSecondCameraAndCriticalHeatLowPowerOrSleepModeStopsIt() {
        let sharing = Self.plan(.both(main: .back)) { $0.isSharingScreen = true }
        #expect(sharing.holdsBoth)
        #expect(!sharing.capturesSmall, "the main camera keeps the pair's format, so it does not restart")
        #expect(Self.plan(.both(main: .back)) { $0.heat = .warm }.holdsBoth)
        #expect(Self.plan(.single(.back)).holdsBoth, "turning off front keeps it paused for face tracking")
        #expect(Self.plan(.single(.back)) { $0.heat = .warm }.holdsBoth)
        #expect(!Self.plan(.single(.back)) { $0.heat = .hot }.holdsBoth)
        #expect(!Self.plan(.single(.back)) { $0.isLowPowerMode = true }.holdsBoth)
        #expect(!Self.plan(.single(.back)) { $0.isSleepModeOn = true }.holdsBoth)
        #expect(!Self.plan(.single(.back), isOn: false).holdsBoth)
        #expect(!Self.plan(.both(main: .back)) { $0.heat = .hot }.holdsBoth)
        #expect(!Self.plan(.both(main: .back)) { $0.isLowPowerMode = true }.holdsBoth)
        #expect(!Self.plan(.both(main: .back)) { $0.isSleepModeOn = true }.holdsBoth)
        #expect(!Self.plan(.both(main: .back), isOn: false).holdsBoth)
        #expect(!Self.plan(.both(main: .back)) {
            $0.isSharingScreen = true
            $0.heat = .hot
        }.holdsBoth)
        #expect(!Self.plan(.both(main: .back)) {
            $0.isSharingScreen = true
            $0.isSleepModeOn = true
        }.holdsBoth)
    }

    @Test func bothCamerasRunUnlessUnsupportedCriticalLowPowerSharingOrSleepMode() {
        #expect(Self.plan(.both(main: .front)).mode == .both(main: .front))
        #expect(Self.plan(.both(main: .front)).bothBlock == nil)
        #expect(Self.plan(.both(main: .front)) { $0.heat = .warm }.bothBlock == nil)
        let blocked: [(CallBothCamerasBlock, (inout CallCameraConditions) -> Void)] = [
            (.unsupported, { $0.canRunBoth = false }),
            (.sharingScreen, { $0.isSharingScreen = true }),
            (.sleepMode, { $0.isSleepModeOn = true }),
            (.heat, { $0.isLowPowerMode = true }),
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

    @Test func bothCamerasComeBackWhenAShareEnds() {
        var choice = CallCameraChoice(isOn: true, mode: .single(.front))
        choice.flip(nil)
        var conditions = Self.cool
        conditions.isSharingScreen = true
        #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.back))
        conditions.isSharingScreen = false
        #expect(CallCameraPolicy.plan(choice, conditions).mode == .both(main: .back))
    }

    /// Nobody's camera turns on without their own tap, so critical heat's or Low Power Mode's end brings the front
    /// camera back only when the person asks for it (the developer, 2026-12-03).
    @Test func heatKeepsOnlyTheCameraThatRunsAndItsEndTurnsNoCameraOn() {
        var choice = CallCameraChoice(isOn: true, mode: .bothCameras)
        var conditions = Self.cool
        conditions.heat = .hot
        let narrowed = choice.narrow(for: CallCameraPolicy.plan(choice, conditions).bothBlock)
        #expect(narrowed)
        #expect(choice.mode == .single(.back))
        conditions.heat = .normal
        #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.back))
        choice.toggleFrontCamera(CallCameraPolicy.plan(choice, conditions).bothBlock)
        #expect(CallCameraPolicy.plan(choice, conditions).mode == .both(main: .back))

        var shared = CallCameraChoice(isOn: true, mode: .bothCameras)
        conditions.isSharingScreen = true
        let sharedNarrowed = shared.narrow(for: CallCameraPolicy.plan(shared, conditions).bothBlock)
        #expect(!sharedNarrowed, "a share keeps the wish")
    }

    @Test func aFlipAfterASwapWhileBothAreStoppedGoesFromTheCameraThatRuns() {
        let blocks: [(inout CallCameraConditions) -> Void] = [
            { $0.isSharingScreen = true }, { $0.isSleepModeOn = true },
        ]
        for block in blocks {
            var conditions = Self.cool
            var choice = CallCameraChoice(isOn: true, mode: .bothCameras)
            choice.swapMain()
            block(&conditions)
            #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.front))
            choice.flip(CallCameraPolicy.plan(choice, conditions).bothBlock)
            #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.back))
        }
    }

    @Test func theBlockIsReportedWhileOneCameraOrNoneRuns() {
        #expect(Self.plan(.single(.front)) { $0.heat = .hot }.bothBlock == .heat)
        #expect(Self.plan(.single(.front)) { $0.isLowPowerMode = true }.bothBlock == .heat)
        let off = Self.plan(.both(main: .back), isOn: false) { $0.canRunBoth = false }
        #expect(off.mode == nil)
        #expect(off.bothBlock == .unsupported)
    }

    @Test func theBackCameraAloneRunsAlone() {
        for isOn in [true, false] {
            let plan = Self.plan(.single(.back), isOn: isOn)
            #expect(plan.mode == (isOn ? .single(.back) : nil))
        }
    }

    @Test func theFlipGoesFromTheFrontCameraToBothAndFromBothOrBackAloneBackToTheFrontCamera() {
        var choice = CallCameraChoice(isOn: true)
        choice.flip(nil)
        #expect(choice.mode == .both(main: .back))
        choice.flip(nil)
        #expect(choice.mode == .single(.front))
        choice.swapMain()
        #expect(choice.mode == .single(.front), "one camera has none to trade places with")
        choice.flip(nil)
        choice.swapMain()
        #expect(choice.mode == .both(main: .front))
        choice.flip(nil)
        #expect(choice.mode == .single(.front), "from both, whichever is main")
        var back = CallCameraChoice(isOn: true, mode: .single(.back))
        back.flip(nil)
        #expect(back.mode == .single(.front), "from the back camera alone, flip returns to front")
    }

    @Test func togglingTheFrontCameraSwitchesBetweenBothAndBackAlone() {
        var choice = CallCameraChoice(isOn: true, mode: .both(main: .back))
        choice.toggleFrontCamera(nil)
        #expect(choice.mode == .single(.back))
        choice.toggleFrontCamera(.heat)
        #expect(choice.mode == .single(.back), "blocked by critical heat or Low Power Mode")
        choice.toggleFrontCamera(.pairFailed)
        #expect(choice.mode == .both(main: .back), "retries after a past pair failure")
        choice.swapMain()
        choice.toggleFrontCamera(nil)
        #expect(choice.mode == .single(.back), "turning off front while swapped leaves back running")
    }

    @Test func givingUpBothKeepsTheMainCameraAloneAndChangesNothingElse() {
        for main in [CallCameraLens.front, .back] {
            var choice = CallCameraChoice(isOn: true, mode: .both(main: main))
            choice.giveUpBoth()
            #expect(choice == CallCameraChoice(isOn: true, mode: .single(main)))
        }
        var off = CallCameraChoice(isOn: false, mode: .bothCameras)
        off.giveUpBoth()
        #expect(off == CallCameraChoice(isOn: false, mode: .single(.back)))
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
            choice.flip(CallCameraPolicy.plan(choice, conditions).bothBlock)
            #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.back))
            choice.flip(CallCameraPolicy.plan(choice, conditions).bothBlock)
            #expect(CallCameraPolicy.plan(choice, conditions).mode == .single(.front))
        }
    }

    @Test func swappingTheCamerasKeepsBothRunningWithTheOtherOneMain() {
        var choice = CallCameraChoice(isOn: true, mode: .bothCameras)
        choice.swapMain()
        #expect(Self.plan(choice.mode).mode == .both(main: .front))
    }

    @Test func bothCamerasShowTheMainWholeAndTheOtherAndALoneCameraTheStripOnlyForAPartnerWithBoth() {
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
