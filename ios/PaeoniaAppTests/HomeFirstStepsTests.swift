import Testing
@testable import PaeoniaApp

struct HomeFirstStepsTests {
    private let othersLoaded: [HomeFirstStep: Bool] = [.memory: true, .countdown: false, .story: false, .topic: false]

    @Test func aRowThatFailedToLoadShowsAsNotDone() {
        let card = HomeFirstSteps.card(progress: HomeFirstStepsProgress(), observed: othersLoaded, failed: [.game])
        #expect(card == HomeFirstSteps(doneSteps: [.memory]))
    }

    @Test func aRowThatIsStillLoadingHidesTheCard() {
        #expect(HomeFirstSteps.card(progress: HomeFirstStepsProgress(), observed: othersLoaded, failed: []) == nil)
    }

    @Test func aClosedCardStaysClosedWhenARowFails() {
        let closed = HomeFirstStepsProgress(doneSteps: [.memory], isClosed: true)
        #expect(HomeFirstSteps.card(progress: closed, observed: othersLoaded, failed: [.game]) == nil)
    }
}
