import Foundation
import Testing
@testable import PaeoniaApp

/// The Games tab: the hub at once, and the first-time steps before the first game.
@MainActor
struct GamesViewModelTests {
    private func viewModel(
        _ env: GamesTestEnvironment
    ) -> GamesViewModel {
        let viewModel = GamesViewModel(dependencies: env.dependencies())
        viewModel.configure(participants: GameFixture.participants)
        return viewModel
    }

    @Test func todaysPickSurvivesPlayHistoryUpdatesAndReopeningTheHub() async throws {
        let state = GameFixture.state(settings: GameFixture.settings(), game: nil)
        let env = GamesTestEnvironment(state: state)
        var overview = RemoteGamesOverview(drawAndGuess: state)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = .gmt
        overview.playDays.today = LockScreenCalendarDate(containing: GameFixture.now, in: utc)
        await env.cache.saveOverview(overview, ownerUserID: GameFixture.me)
        let model = viewModel(env)
        await model.reload()
        let pick = try #require(model.hubTodaysPick?.kind)

        // Either partner opening today's pick updates the shared play history.
        overview.presence = [RemoteGamePresence(
            kind: pick, myPresent: false, partnerPresent: false,
            lastInviteAt: nil, lastPlayedAt: GameFixture.now
        )]
        await env.cache.saveOverview(overview, ownerUserID: GameFixture.me)
        await model.reload()
        #expect(model.hubTodaysPick?.kind == pick)
        let reopened = viewModel(env)
        await reopened.reload()
        #expect(reopened.hubTodaysPick?.kind == pick)
    }

    private let ludo = GamesDestination.game(.ludo)

    @Test func anUnseenDrawingResultStaysInRightNowAndCanBeSnoozed() async {
        let state = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .choosingWord, turn: GameFixture.partner),
            round: GameFixture.round(state: .solved, drawer: GameFixture.me, hasDrawing: true)
        )
        let env = GamesTestEnvironment(state: state)
        env.gateway.setStateToLoad(state)
        let viewModel = viewModel(env)
        await viewModel.load()

        #expect(viewModel.drawAndGuess.isYourTurn)
        #expect(viewModel.cardContext(for: .drawAndGuess, isOnHub: true).hide != nil)

        // Dismissing the result locally restores the partner's next turn at once.
        await viewModel.drawAndGuess.game.reload()
        await viewModel.drawAndGuess.game.continueFromReveal()
        await viewModel.reload()
        #expect(!viewModel.drawAndGuess.isYourTurn)
        #expect(viewModel.cardContext(for: .drawAndGuess, isOnHub: true).hide == nil)
    }

    @Test func theHubAppearsBeforeAnIndividualGamesReadFinishes() async {
        let env = GamesTestEnvironment(state: nil)
        env.gateway.setStateToLoad(GameFixture.state(settings: GameFixture.settings(), game: nil))
        let gate = GamesStateReadGate()
        env.gateway.holdStateRead(with: gate)
        let model = viewModel(env)
        let loading = Task { await model.load() }
        #expect(await waitUntil { await gate.isWaiting })

        #expect(model.screen == .hub)
        model.open(ludo)
        #expect(model.introStep != nil || model.destinationToOpen == ludo)

        await gate.open()
        await loading.value
    }

    private func step(_ viewModel: GamesViewModel) -> String {
        switch viewModel.introStep {
        case .setup: "setup"
        case .partnerPicked: "partnerPicked"
        case .mark: "mark"
        case nil: "none"
        }
    }

    /// A phone that has read this person's marks: none drawn, or one.
    private func viewModel(
        _ env: GamesTestEnvironment, savedMark: Bool, markPrompt: BoardMarkPrompt
    ) -> GamesViewModel {
        var dependencies = env.dependencies()
        let mine = savedMark ? RemoteBoardGameMark(drawing: "", updatedAt: GameFixture.now) : nil
        dependencies.boardGamesCache = InMemoryBoardGamesCache(
            marks: RemoteBoardGameMarks(userID: GameFixture.me, mine: mine, partner: nil),
            ownerUserID: GameFixture.me
        )
        dependencies.markPrompt = markPrompt
        let viewModel = GamesViewModel(dependencies: dependencies)
        viewModel.configure(participants: GameFixture.participants)
        return viewModel
    }

    @Test func theFirstBoardGameAsksForAMarkAfterSetupOnceAndClosingItOpensTheGame() async {
        let env = GamesTestEnvironment(state: GameFixture.state(settings: nil, game: nil))
        env.gateway.setStateToLoad(GameFixture.state(settings: GameFixture.settings(), game: nil))
        let prompt = BoardMarkPrompt.inMemory()
        let viewModel = viewModel(env, savedMark: false, markPrompt: prompt)
        await viewModel.load()
        viewModel.open(ludo)

        await viewModel.finishSetup()

        #expect(step(viewModel) == "mark")
        #expect(viewModel.destinationToOpen == nil)
        #expect(prompt.wasShown())

        // Closing the mark sheet, saved or not, opens the game.
        viewModel.introDismissed()
        #expect(step(viewModel) == "none")
        #expect(viewModel.destinationToOpen == ludo)

        // The next board game opens at once.
        viewModel.destinationToOpen = nil
        viewModel.open(.game(.connectFour))
        #expect(step(viewModel) == "none")
        #expect(viewModel.destinationToOpen == .game(.connectFour))
    }

    @Test func aBoardGameOpenedAfterAnotherGameStillAsksForAMark() async {
        let state = GameFixture.state(settings: GameFixture.settings(), game: nil)
        let env = GamesTestEnvironment(state: state)
        env.gateway.setStateToLoad(state)
        let viewModel = viewModel(env, savedMark: false, markPrompt: .inMemory())
        await viewModel.load()

        viewModel.open(.game(.storyChain))
        #expect(step(viewModel) == "none")
        #expect(viewModel.destinationToOpen == .game(.storyChain))

        viewModel.destinationToOpen = nil
        viewModel.open(.game(.dotsAndBoxes))
        #expect(step(viewModel) == "mark")
        viewModel.introDismissed()
        #expect(viewModel.destinationToOpen == .game(.dotsAndBoxes))
    }

    @Test func aBoardGameOpensAtOnceForSomeoneWithAMarkOrAlreadyAsked() async {
        let state = GameFixture.state(settings: GameFixture.settings(), game: nil)
        for (savedMark, prompt) in [(true, BoardMarkPrompt.inMemory()), (false, .inMemory(shown: true))] {
            let env = GamesTestEnvironment(state: state)
            env.gateway.setStateToLoad(state)
            let viewModel = viewModel(env, savedMark: savedMark, markPrompt: prompt)
            await viewModel.load()
            viewModel.open(ludo)
            #expect(viewModel.destinationToOpen == ludo)
            #expect(step(viewModel) == "none")
        }
    }

    @Test func finishingSetupSavesTheChoicesAndOpensTheSelectedGame() async {
        let env = GamesTestEnvironment(state: GameFixture.state(settings: nil, game: nil))
        let afterSetup = GameFixture.state(
            settings: GameFixture.settings(),
            game: nil
        )
        env.gateway.setStateToLoad(afterSetup)
        let viewModel = viewModel(env)
        await viewModel.load()
        viewModel.open(ludo)
        viewModel.draftPlayStyle = .together
        viewModel.draftLanguage = .nb

        await viewModel.finishSetup()

        #expect(env.gateway.calls.contains("setSettings"))
        #expect(viewModel.screen == .hub)
        #expect(step(viewModel) == "none")
        #expect(viewModel.destinationToOpen == ludo)

        // The next game opens at once.
        viewModel.destinationToOpen = nil
        viewModel.open(.game(.connectFour))
        #expect(viewModel.destinationToOpen == .game(.connectFour))
    }

    @Test func cancellingFirstSetupDoesNotStartAGame() async {
        let env = GamesTestEnvironment(state: GameFixture.state(settings: nil, game: nil))
        let viewModel = viewModel(env)
        await viewModel.load()
        viewModel.open(.game(.storyChain))
        #expect(step(viewModel) == "setup")
        viewModel.introDismissed()
        #expect(viewModel.destinationToOpen == nil)
        #expect(!env.gateway.calls.contains("setSettings"))
    }

    @Test func thePartnerWhoArrivesLaterSeesWhatWasPickedOnceBeforeTheFirstGame() async {
        let state = GameFixture.state(
            settings: GameFixture.settings(by: GameFixture.partner),
            game: nil
        )
        let env = GamesTestEnvironment(state: state)
        env.gateway.setStateToLoad(state)
        let viewModel = viewModel(env)

        await viewModel.load()
        #expect(viewModel.screen == .hub)
        viewModel.open(ludo)
        guard case let .partnerPicked(settings) = viewModel.introStep else {
            Issue.record("Expected the partner-picked moment, got \(step(viewModel))")
            return
        }
        #expect(settings.updatedByUserID == GameFixture.partner)

        await viewModel.acknowledgePartnerPicked()
        #expect(env.gateway.calls.contains("markSettingsSeen"))
        #expect(step(viewModel) == "none")
        #expect(viewModel.destinationToOpen == ludo)

        // A new view model on the same cache opens games at once.
        let again = self.viewModel(env)
        await again.load()
        again.open(ludo)
        #expect(step(again) == "none")
        #expect(again.destinationToOpen == ludo)
    }

    @Test func aSlowFailedAcknowledgmentOpensTheGameRightAwayAndLeavesTheChoicesUnseen() async {
        let state = GameFixture.state(settings: GameFixture.settings(by: GameFixture.partner), game: nil)
        let env = GamesTestEnvironment(state: state)
        env.gateway.setStateToLoad(state)
        let gate = GamesStateReadGate()
        env.gateway.holdSettingsSeen(with: gate)
        env.gateway.fail("markSettingsSeen")
        let model = viewModel(env)
        await model.load()
        model.open(ludo)

        let acknowledgment = Task { await model.acknowledgePartnerPicked() }
        #expect(await waitUntil { await gate.isWaiting })
        #expect(step(model) == "none")
        #expect(model.destinationToOpen == ludo)
        model.destinationToOpen = nil

        await gate.open()
        await acknowledgment.value
        #expect(model.destinationToOpen == nil)
        model.open(.game(.connectFour))
        #expect(step(model) == "partnerPicked")
        #expect(model.destinationToOpen == nil)
    }

    @Test func aLateOverviewReadNeverHidesNewerSettingsOrReturnsAfterAPurge() async {
        let cache = InMemoryGamesCache()
        func overview(_ settings: RemoteGameSettings?) -> RemoteGamesOverview {
            RemoteGamesOverview(
                userID: GameFixture.me,
                partnerUserID: GameFixture.partner,
                coupleID: DeveloperScenarioFixture.coupleID,
                settings: settings,
                presence: []
            )
        }
        let beforeSetup = overview(nil)
        let afterSetup = overview(GameFixture.settings())

        // A read starts, the live feed saves the finished setup, then the read answers from before it.
        let early = await cache.beginOverviewFetch()
        await cache.saveOverview(afterSetup, ownerUserID: GameFixture.me)
        #expect(await cache.saveFetchedOverview(beforeSetup, ownerUserID: GameFixture.me, ticket: early) == false)
        #expect(await cache.document(ownerUserID: GameFixture.me).overview == afterSetup)

        // A live update sent before the settings changed does not hide a read that has them.
        await cache.saveOverview(beforeSetup, ownerUserID: GameFixture.me)
        let late = await cache.beginOverviewFetch()
        await cache.saveOverview(beforeSetup, ownerUserID: GameFixture.me)
        #expect(await cache.saveFetchedOverview(afterSetup, ownerUserID: GameFixture.me, ticket: late))

        // A read that started before a purge is not saved after it.
        let beforePurge = await cache.beginOverviewFetch()
        await cache.clearAll()
        #expect(await cache.saveFetchedOverview(afterSetup, ownerUserID: GameFixture.me, ticket: beforePurge) == false)
        #expect(await cache.document(ownerUserID: GameFixture.me).overview == nil)
    }
}

@MainActor
extension GamesViewModelTests {
    @Test func aGamesStoreChangeReloadsTheHubEvenInABurst() async {
        let env = GamesTestEnvironment(state: nil)
        func overview(_ settings: RemoteGameSettings?) -> RemoteGamesOverview {
            RemoteGamesOverview(
                userID: GameFixture.me,
                partnerUserID: GameFixture.partner,
                coupleID: DeveloperScenarioFixture.coupleID,
                settings: settings,
                presence: []
            )
        }
        await env.cache.saveOverview(overview(nil), ownerUserID: GameFixture.me)
        let viewModel = viewModel(env)
        await viewModel.load()
        #expect(viewModel.settings == nil)
        let observing = Task { await viewModel.observeStoreChanges() }
        defer { observing.cancel() }

        await env.cache.saveOverview(overview(GameFixture.settings()), ownerUserID: GameFixture.me)
        // The observer subscribes in a task, so a write posted before it listens is lost.
        // Posting again each poll also makes a burst.
        #expect(await waitUntil {
            for _ in 0..<5 {
                LocalStoreChanges.post(.games, ownerUserID: GameFixture.me)
            }
            return await viewModel.settings == GameFixture.settings()
        })
    }
}
