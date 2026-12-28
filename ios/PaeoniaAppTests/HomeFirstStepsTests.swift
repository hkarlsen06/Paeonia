import Foundation
import Testing
@testable import PaeoniaApp

struct HomeFirstStepsTests {
    private let othersLoaded: [HomeFirstStep: Bool] = [
        .decoration: false, .memory: true, .countdown: false, .camera: false, .topic: false,
    ]

    @Test func aRowThatFailedToLoadShowsAsNotDone() {
        let card = HomeFirstSteps.card(progress: HomeFirstStepsProgress(), observed: othersLoaded, failed: [.game])
        #expect(card == HomeFirstSteps(doneSteps: [.memory]))
    }

    @Test func aRowThatIsStillLoadingHidesTheCard() {
        #expect(HomeFirstSteps.card(progress: HomeFirstStepsProgress(), observed: othersLoaded, failed: []) == nil)
    }

    @Test func aCardSavedBeforeTheCameraRowKeepsItsTicks() throws {
        let saved = Data(#"{"doneSteps":["story","game"],"isClosed":false}"#.utf8)
        let progress = try JSONDecoder().decode(HomeFirstStepsProgress.self, from: saved)
        #expect(progress == HomeFirstStepsProgress(doneSteps: [.camera, .game]))
    }

    @Test func aClosedCardStaysClosedWhenARowFails() {
        let closed = HomeFirstStepsProgress(doneSteps: [.memory], isClosed: true)
        #expect(HomeFirstSteps.card(progress: closed, observed: othersLoaded, failed: [.game]) == nil)
    }
}
