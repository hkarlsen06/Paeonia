import Testing
@testable import PaeoniaApp

struct CallLaneRunTests {
    @Test func framesBeforeTheStartEndsDoNotCount() {
        var run = CallLaneRun()
        let start = run.started()
        #expect(run.frameArrived() == nil)
        run.startEnded(start)
        #expect(run.frameArrived() == start)
        #expect(run.frameArrived() == nil)
    }

    @Test func aStartThatEndsAfterAPauseAndResumeLeavesTheResumeWaiting() {
        var run = CallLaneRun()
        let start = run.started()
        run.paused()
        run.resumed()
        let resume = run.generation
        run.startEnded(start)
        #expect(run.frameArrived() == resume)
    }

    @Test func aStartThatEndsAfterTheLaneStartedAgainArmsNothing() {
        var run = CallLaneRun()
        let first = run.started()
        run.stopped()
        let second = run.started()
        run.startEnded(first)
        #expect(run.frameArrived() == nil)
        run.startEnded(second)
        #expect(run.frameArrived() == second)
    }

    @Test func aLanePausedBeforeItsStartEndsStaysOffAndWaitsForNoFrame() {
        var run = CallLaneRun()
        let start = run.started()
        run.paused()
        run.startEnded(start)
        #expect(!run.isEnabled)
        #expect(run.frameArrived() == nil)
    }
}
