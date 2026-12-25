import Foundation
import Testing
@testable import PaeoniaApp

/// The guess carries what the player saw: the speed bonus tier on screen (2
/// within 15 seconds, 1 within 30, else 0), how long they had looked at the
/// drawing on the phone's clock, and how many letter hints they used.
@MainActor
struct DrawAndGuessSpeedBonusClaimTests {
    private let clock = SimClock(start: GameFixture.now)
    private let env = GamesTestEnvironment(state: nil)

    private func makeViewModel(
        _ environment: GamesTestEnvironment,
        live: WidgetLiveDrawing? = nil
    ) -> DrawAndGuessViewModel {
        var dependencies = environment.dependencies(live: live)
        let clock = clock
        dependencies.now = { clock.now }
        return DrawAndGuessViewModel(
            dependencies: dependencies,
            participants: GameFixture.participants,
            heartbeatInterval: .seconds(3_600),
            tickInterval: .seconds(3_600)
        )
    }

    @Test func aCorrectGuessInsideTheWindowClaimsTheBonusAndTheSolveTime() async throws {
        let environment = GamesTestEnvironment(state: GameFixture.guessing)
        let viewModel = makeViewModel(environment)
        await viewModel.reload()
        let seen = await waitUntil { viewModel.localFirstSeenAt[GameFixture.roundID] != nil }
        #expect(seen)

        clock.advance(12)
        try typeWord("umbrella", into: viewModel)

        let payload = try await queuedGuess(environment)
        #expect(payload.isCorrect)
        #expect(payload.speedBonus == 2)
        #expect(payload.solveMs == 12_000)
        #expect(payload.hintsUsed == 0)
    }

    @Test func aCorrectGuessAfterTheWindowClaimsNoBonusButKeepsTheSolveTime() async throws {
        let environment = GamesTestEnvironment(state: GameFixture.guessing)
        let viewModel = makeViewModel(environment)
        await viewModel.reload()
        let seen = await waitUntil { viewModel.localFirstSeenAt[GameFixture.roundID] != nil }
        #expect(seen)

        clock.advance(31)
        try typeWord("umbrella", into: viewModel)

        let payload = try await queuedGuess(environment)
        #expect(payload.speedBonus == 0)
        #expect(payload.solveMs == 31_000)
    }

    /// The guesser watches live while the drawer has the canvas open. The
    /// 30 seconds start at the drawer's first stroke, not when the canvas opened.
    private func watchingLiveUntilFirstStroke(
        _ environment: GamesTestEnvironment
    ) async throws -> DrawAndGuessViewModel {
        let (room, connection) = makeOfflineLiveRoom()
        let viewModel = makeViewModel(environment, live: room)
        viewModel.configure(participants: GameFixture.participants)
        await viewModel.reload()
        connection.onMessage?(WidgetLiveMessage(type: .welcome, id: "me", peers: 1))
        connection.onMessage?(WidgetLiveMessage(type: .hello, from: "partner", role: "drawing"))
        viewModel.recompute()
        #expect(viewModel.phase == .watchingLive)
        #expect(viewModel.localFirstSeenAt[GameFixture.roundID] == nil)
        #expect(viewModel.speedBonus == .open)

        // The drawer was busy with something else for a minute before drawing.
        clock.advance(60)
        sendPartnerCanvasSnapshot(on: connection)
        viewModel.recompute()
        #expect(viewModel.localFirstSeenAt[GameFixture.roundID] == clock.now)
        #expect(viewModel.speedBonusRemaining() == 30)
        return viewModel
    }

    private var partnerDrawingLive: RemoteDrawAndGuessState {
        GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.me),
            round: GameFixture.round(state: .drawing, drawer: GameFixture.partner)
        )
    }

    @Test func aLiveGuessWithinThirtySecondsOfTheFirstStrokeClaimsTheBonus() async throws {
        let environment = GamesTestEnvironment(state: partnerDrawingLive)
        let viewModel = try await watchingLiveUntilFirstStroke(environment)

        clock.advance(20)
        #expect(viewModel.speedBonusRemaining() == 10)
        try typeWord("umbrella", into: viewModel)

        let payload = try await queuedGuess(environment)
        #expect(payload.speedBonus == 1)
        #expect(payload.solveMs == 20_000)
    }

    @Test func aLiveGuessMoreThanThirtySecondsAfterTheFirstStrokeClaimsNoBonus() async throws {
        let environment = GamesTestEnvironment(state: partnerDrawingLive)
        let viewModel = try await watchingLiveUntilFirstStroke(environment)

        clock.advance(31)
        #expect(!viewModel.speedBonusIsAvailable)
        try typeWord("umbrella", into: viewModel)

        let payload = try await queuedGuess(environment)
        #expect(payload.speedBonus == 0)
        #expect(payload.solveMs == 31_000)
    }

    @Test func aLiveStrokeStartsNoClockForSomeoneWhoFollowsTheDrawingByItsDescription() async throws {
        let environment = GamesTestEnvironment(state: partnerDrawingLive)
        let (room, connection) = makeOfflineLiveRoom()
        let viewModel = makeViewModel(environment, live: room)
        viewModel.followsDrawingByDescription = true
        viewModel.configure(participants: GameFixture.participants)
        await viewModel.reload()
        connection.onMessage?(WidgetLiveMessage(type: .welcome, id: "me", peers: 1))
        connection.onMessage?(WidgetLiveMessage(type: .hello, from: "partner", role: "drawing"))
        sendPartnerCanvasSnapshot(on: connection)
        viewModel.recompute()

        #expect(viewModel.phase == .watchingLive)
        #expect(viewModel.localFirstSeenAt[GameFixture.roundID] == nil)
        #expect(viewModel.speedBonus == .open)
    }

    @Test func aGuessBeforeThePlayerSawAnythingClaimsTheBonusWithoutASolveTime() async throws {
        let drawingState = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.me),
            round: GameFixture.round(state: .drawing, drawer: GameFixture.partner)
        )
        let environment = GamesTestEnvironment(state: drawingState)
        let viewModel = makeViewModel(environment)
        await viewModel.reload()
        #expect(viewModel.phase == .waitingForDrawing)

        try typeWord("umbrella", into: viewModel)

        let payload = try await queuedGuess(environment)
        #expect(payload.speedBonus == 2)
        #expect(payload.solveMs == nil)
    }

    @Test func theClaimIgnoresThePlayStyle() async throws {
        let together = GameFixture.state(
            settings: RemoteGameSettings(
                coupleID: DeveloperScenarioFixture.coupleID,
                playStyle: .together,
                language: .en,
                updatedByUserID: GameFixture.me,
                createdAt: GameFixture.now,
                updatedAt: GameFixture.now
            ),
            game: GameFixture.game(state: .guessing, turn: GameFixture.me),
            round: GameFixture.round(state: .guessing, drawer: GameFixture.partner, hasDrawing: true)
        )
        let environment = GamesTestEnvironment(state: together)
        let viewModel = makeViewModel(environment)
        await viewModel.reload()
        let seen = await waitUntil { viewModel.localFirstSeenAt[GameFixture.roundID] != nil }
        #expect(seen)
        #expect(viewModel.speedBonus == .hidden)

        clock.advance(5)
        try typeWord("umbrella", into: viewModel)

        let payload = try await queuedGuess(environment)
        #expect(payload.speedBonus == 2)
        #expect(payload.solveMs == 5_000)
    }

    @Test func aWrongGuessClaimsNothing() async throws {
        let environment = GamesTestEnvironment(state: GameFixture.guessing)
        let viewModel = makeViewModel(environment)
        await viewModel.reload()

        try typeWord("umbrelle", into: viewModel)

        let payload = try await queuedGuess(environment)
        #expect(!payload.isCorrect)
        #expect(payload.speedBonus == nil)
        #expect(payload.solveMs == nil)
        #expect(payload.hintsUsed == nil)
    }

    @Test func theQueuedGuessSendsTheClaimToTheServerEvenWhenItWaitedOffline() async throws {
        let payload = GameGuessPayload(
            id: UUID(),
            roundID: GameFixture.roundID,
            guess: "umbrella",
            isCorrect: true,
            createdAt: GameFixture.now,
            speedBonus: 2,
            solveMs: 12_000,
            hintsUsed: 1
        )
        let wrong = GameGuessPayload(
            id: UUID(),
            roundID: GameFixture.roundID,
            guess: "cat",
            isCorrect: false,
            createdAt: GameFixture.now
        )
        let handler = SubmitGameGuessPendingOperationHandler(gateway: env.gateway, cache: env.cache)

        _ = try await handler.send(try snapshot(.submitGameGuess, wrong), context: syncContext(env.pending))
        _ = try await handler.send(try snapshot(.submitGameGuess, payload), context: syncContext(env.pending))

        #expect(env.gateway.guesses == ["cat", "umbrella"])
        #expect(env.gateway.guessClaims == [
            ScriptedGamesGateway.GuessClaim(speedBonus: nil, solveMs: nil, hintsUsed: nil),
            ScriptedGamesGateway.GuessClaim(speedBonus: 2, solveMs: 12_000, hintsUsed: 1),
        ])
    }
}
