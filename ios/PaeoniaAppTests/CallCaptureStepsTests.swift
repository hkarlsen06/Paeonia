import Testing
@testable import PaeoniaApp

struct CallCaptureStepsTests {
    private typealias Lanes = CallByLane<CallLaneCapture>

    private static func alone(_ lens: CallCameraLens, small: Bool = false) -> CallLensCapture {
        CallLensCapture(lens: lens, setup: .alone, isSmall: small)
    }

    private static func pair(_ lens: CallCameraLens) -> CallLensCapture {
        CallLensCapture(lens: lens, setup: .pair, isSmall: false)
    }

    private static func plan(
        _ first: CallCameraLens?, _ second: CallCameraLens?, small: Bool = false, holdsBoth: Bool = false
    ) -> CallCapturePlan {
        CallCapturePlan(
            lanes: CallByLane(first: first, second: second), isSmall: small, holdsBoth: holdsBoth,
            maxFramesPerSecond: 30, crops: CallByLane(repeating: nil))
    }

    private static func steps(
        _ current: Lanes, _ plan: CallCapturePlan, interrupted: Bool = false
    ) -> [CallCaptureStep] {
        CallCaptureSteps.steps(from: current, to: plan, isInterrupted: interrupted)
    }

    @Test func aFlipStopsTheCameraBeforeItStartsTheOther() {
        let running = Lanes(first: .running(Self.alone(.front)), second: .off)
        #expect(Self.steps(running, Self.plan(.back, nil)) == [.stop(.first), .start(.first, Self.alone(.back))])
    }

    @Test func theSamePlanAgainChangesNothing() {
        let running = Lanes(first: .running(Self.pair(.front)), second: .running(Self.pair(.back)))
        #expect(Self.steps(running, Self.plan(.front, .back, holdsBoth: true)).isEmpty)
    }

    @Test func aCameraRunningAloneStartsAgainAsOneOfAPairBeforeTheSecondStarts() {
        let running = Lanes(first: .running(Self.alone(.front)), second: .off)
        #expect(Self.steps(running, Self.plan(.front, .back, holdsBoth: true)) == [
            .stop(.first), .start(.first, Self.pair(.front)), .start(.second, Self.pair(.back)),
        ])
    }

    @Test func aCameraThePolicyStopsForNowPausesAndComesBackWithoutAStart() {
        let both = Lanes(first: .running(Self.pair(.front)), second: .running(Self.pair(.back)))
        #expect(Self.steps(both, Self.plan(.front, nil, holdsBoth: true)) == [.pause(.second)])

        let paused = Lanes(first: .running(Self.pair(.front)), second: .paused(Self.pair(.back)))
        #expect(Self.steps(paused, Self.plan(.front, nil, holdsBoth: true)).isEmpty)
        #expect(Self.steps(paused, Self.plan(.front, .back, holdsBoth: true)) == [.resume(.second)])
    }

    @Test func aCameraThePersonTurnsOffStops() {
        let both = Lanes(first: .running(Self.pair(.front)), second: .running(Self.pair(.back)))
        #expect(Self.steps(both, Self.plan(nil, .back)) == [.stop(.first)])
    }

    @Test func aShareKeepsThePairsFormatAndOnlyPausesTheSecondCamera() {
        let both = Lanes(first: .running(Self.pair(.front)), second: .running(Self.pair(.back)))
        #expect(Self.steps(both, Self.plan(.front, nil, small: true, holdsBoth: true)) == [.pause(.second)])

        let paused = Lanes(first: .running(Self.pair(.front)), second: .paused(Self.pair(.back)))
        #expect(Self.steps(paused, Self.plan(.front, .back, holdsBoth: true)) == [.resume(.second)])
    }

    @Test func aPausedCameraStopsBeforeTheOtherRestarts() {
        let paused = Lanes(first: .running(Self.pair(.back)), second: .paused(Self.pair(.front)))
        #expect(Self.steps(paused, Self.plan(.back, nil, small: true)) == [
            .stop(.first), .stop(.second), .start(.first, Self.alone(.back, small: true)),
        ])
    }

    @Test func aLensThePausedLaneHoldsIsFreedBeforeTheOtherLaneStartsIt() {
        let paused = Lanes(first: .running(Self.pair(.back)), second: .paused(Self.pair(.front)))
        let steps = Self.steps(paused, Self.plan(.front, nil, holdsBoth: true))
        #expect(steps == [.stop(.first), .stop(.second), .start(.first, Self.alone(.front))])
    }

    @Test func turningTheCameraOffStopsEveryLane() {
        let paused = Lanes(first: .running(Self.pair(.back)), second: .paused(Self.pair(.front)))
        #expect(Self.steps(paused, .off) == [.stop(.first), .stop(.second)])
    }

    @Test func aNewSizeWaitsWhileIOSHasTheCamerasStopped() {
        let running = Lanes(first: .running(Self.alone(.front)), second: .off)
        #expect(Self.steps(running, Self.plan(.front, nil, small: true), interrupted: true).isEmpty)
        #expect(Self.steps(running, Self.plan(.front, nil, small: true)) == [
            .stop(.first), .start(.first, Self.alone(.front, small: true)),
        ])
    }
}
