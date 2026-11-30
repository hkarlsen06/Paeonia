import Testing
@testable import PaeoniaApp

struct CallFirstFrameWaitTests {
    @Test func framesBeforeTheStartEndsDoNotCount() {
        var wait = CallFirstFrameWait()
        let start = wait.started()
        #expect(wait.frameArrived() == nil)
        wait.startEnded(start)
        #expect(wait.frameArrived() == start)
        #expect(wait.frameArrived() == nil)
    }

    @Test func aStartThatEndsAfterAPauseAndResumeLeavesTheResumeWaiting() {
        var wait = CallFirstFrameWait()
        let start = wait.started()
        wait.paused()
        wait.resumed()
        let resume = wait.generation
        wait.startEnded(start)
        #expect(wait.frameArrived() == resume)
    }

    @Test func aStartThatEndsAfterTheLaneStartedAgainArmsNothing() {
        var wait = CallFirstFrameWait()
        let first = wait.started()
        wait.stopped()
        let second = wait.started()
        wait.startEnded(first)
        #expect(wait.frameArrived() == nil)
        wait.startEnded(second)
        #expect(wait.frameArrived() == second)
    }

    @Test func aPausedLaneWaitsForNoFrame() {
        var wait = CallFirstFrameWait()
        let start = wait.started()
        wait.paused()
        wait.startEnded(start)
        #expect(wait.frameArrived() == nil)
    }
}
