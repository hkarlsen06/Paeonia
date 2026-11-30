import Testing
@testable import PaeoniaApp

struct CallCameraPlanTests {
    private static let cool = CallCameraConditions(
        canRunBoth: true, isSharingScreen: false, isSleepModeOn: false, heat: .normal)

    private static func plan(
        _ mode: CallCameraMode, isOn: Bool = true, _ change: (inout CallCameraConditions) -> Void = { _ in }
    ) -> CallCameraPlan {
        var conditions = cool
        change(&conditions)
        return CallCameraPolicy.plan(CallCameraChoice(isOn: isOn, mode: mode), conditions)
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
        choice.setBoth(true)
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

    @Test func turningBothOffKeepsTheMainCamera() {
        var choice = CallCameraChoice(isOn: true, mode: .both(main: .front))
        choice.setBoth(false)
        #expect(choice.mode == .single(.front))
    }

    @Test func theFlipSwitchesTheCameraAloneOrWhichOfBothIsMain() {
        #expect(CallCameraMode.single(.front).flipped == .single(.back))
        #expect(CallCameraMode.both(main: .back).flipped == .both(main: .front))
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
