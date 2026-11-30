import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
struct PiccanteSniffAnswerTests {
    private func model(for scenario: DeveloperScenario) async -> PiccanteViewModel {
        var dependencies = GamesTestEnvironment(state: nil).dependencies()
        DeveloperPiccanteFixture.configure(&dependencies, for: scenario)
        let model = PiccanteViewModel(dependencies: dependencies)
        model.configure(participants: DeveloperGamesFixture.participants)
        await model.reload()
        return model
    }

    @Test func answerShowsUntilTheBiteThatEndsTheTurn() async throws {
        let model = await model(for: .piccanteBiting)
        await model.act(.sniff, tile: 6)
        #expect(model.shownSniff == PiccanteSniff(tile: 6, hasChili: false))
        await model.act(.bite, tile: 6)
        #expect(model.game?.mySniff != nil)
        #expect(model.shownSniff == nil)
    }

    @Test func earlierTurnsSniffStaysOnlyAsTheTileMark() async throws {
        let model = await model(for: .piccanteSniffHot)
        #expect(model.game?.mySniff != nil)
        #expect(model.shownSniff == nil)
    }
}
