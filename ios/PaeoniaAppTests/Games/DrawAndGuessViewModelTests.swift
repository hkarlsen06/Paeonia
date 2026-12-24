import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

/// The whole Draw & Guess flow through `DrawAndGuessViewModel`, on in-memory parts.
@MainActor
struct DrawAndGuessViewModelTests {
    func environment(_ state: RemoteDrawAndGuessState) -> GamesTestEnvironment {
        GamesTestEnvironment(state: state)
    }

    var yourTurn: RemoteDrawAndGuessState {
        GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .choosingWord, turn: GameFixture.me, roundID: nil),
            choices: GameFixture.choices
        )
    }

    var guessing: RemoteDrawAndGuessState {
        GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .guessing, turn: GameFixture.me),
            round: GameFixture.round(state: .guessing, drawer: GameFixture.partner, hasDrawing: true)
        )
    }

    private func tile(_ letter: Character, in viewModel: DrawAndGuessViewModel) throws -> DrawAndGuessTile {
        let used = viewModel.slots.placedTileIDs
        return try #require(viewModel.tiles.first { $0.letter == letter && !used.contains($0.id) })
    }

    private func type(_ word: String, into viewModel: DrawAndGuessViewModel) throws {
        for letter in word.uppercased() where letter != " " {
            viewModel.placeTile(try tile(letter, in: viewModel))
        }
    }

    // MARK: Picking and drawing

    @Test func pickingAWordQueuesItAndStartsTheRoundOnThePhone() async throws {
        let env = environment(yourTurn)
        let viewModel = env.viewModel()
        await viewModel.reload()

        await viewModel.chooseWord(try #require(viewModel.choices.first { $0.difficulty == .medium }))

        #expect(viewModel.phase == .drawing)
        #expect(viewModel.round?.word == "umbrella")
        #expect(viewModel.sendState.isWaiting)
        let queued = await env.queued(.pickDrawWord)
        #expect(queued.count == 1)
        let payload = try JSONDecoder().decode(GamePickWordPayload.self, from: try #require(queued.first?.requestData))
        #expect(payload.wordID == "en-medium-umbrella")
        #expect(payload.gameID == GameFixture.gameID)
    }

    @Test func aCustomWordIsCheckedAndSentWithoutAWordId() async throws {
        let env = environment(yourTurn)
        let viewModel = env.viewModel()
        await viewModel.reload()

        viewModel.customWord = "a"
        #expect(viewModel.customWordValidation == .invalid(.tooShort))
        viewModel.customWord = "x1y"
        #expect(viewModel.customWordValidation == .invalid(.notAllowedCharacter))
        viewModel.customWord = "  my  moms   dog "
        #expect(viewModel.customWordValidation == .valid("my moms dog"))

        await viewModel.chooseCustomWord()

        let payload = try JSONDecoder().decode(
            GamePickWordPayload.self,
            from: try #require(await env.queued(.pickDrawWord).first?.requestData)
        )
        #expect(payload.choice == .custom)
        #expect(payload.word == "my moms dog")
        #expect(payload.wordID == nil)
        #expect(payload.points == 2)
        #expect(viewModel.customWord.isEmpty)
    }

    @Test func aCustomWordThatBreaksTheRulesIsNotSent() async {
        let env = environment(yourTurn)
        let viewModel = env.viewModel()
        await viewModel.reload()
        viewModel.customWord = "one two three four"

        await viewModel.chooseCustomWord()

        #expect(viewModel.customWordValidation == .invalid(.tooManyWords))
        #expect(await env.queued(.pickDrawWord).isEmpty)
    }

    @Test func doneQueuesTheDrawingAfterThePickAndMovesOnToWaiting() async throws {
        let env = environment(yourTurn)
        let viewModel = env.viewModel()
        await viewModel.reload()
        await viewModel.chooseWord(try #require(viewModel.choices.first))
        viewModel.board.canvasDidLayout(side: 320)
        viewModel.board.replace(with: GameFixture.umbrella())

        #expect(viewModel.canFinishDrawing)
        await viewModel.finishDrawing()

        #expect(viewModel.phase == .waitingForGuess)
        let ready = try await env.pending.readyOperations(ownerUserID: GameFixture.me, limit: 10, now: .distantFuture)
        #expect(ready.compactMap(\.operationKind) == [.pickDrawWord, .submitGameDrawing])
        #expect(viewModel.round?.isDrawingSent == true)
    }

    @Test func theDrawerIsToldTheDrawingIsSentOnlyOnceTheServerHasIt() async throws {
        let env = environment(yourTurn)
        let viewModel = env.viewModel()
        await viewModel.reload()
        await viewModel.chooseWord(try #require(viewModel.choices.first))
        viewModel.board.canvasDidLayout(side: 320)
        viewModel.board.replace(with: GameFixture.umbrella())
        await viewModel.finishDrawing()

        #expect(viewModel.phase == .waitingForGuess)
        #expect(viewModel.drawingSendState == .sending)
        #expect(viewModel.sentStatus == .notSent)

        // The try finds no connection, so the drawing stays on the phone.
        let drawing = try #require(await env.queued(.submitGameDrawing).first)
        try await env.pending.markRetryableFailure(
            clientOperationID: drawing.operation.id,
            failure: PendingSyncFailure(URLError(.notConnectedToInternet)), nextRetryAt: nil, at: GameFixture.now
        )
        await viewModel.reload()
        #expect(viewModel.drawingSendState == .heldOnPhone)
        #expect(viewModel.sentStatus == .notSent)

        // The server has the drawing. Its answer to this phone got lost, so the write still waits.
        let roundID = try #require(viewModel.round?.id)
        await env.cache.saveState(
            GameFixture.state(
                settings: GameFixture.settings(),
                game: GameFixture.game(state: .guessing, turn: GameFixture.partner, roundID: roundID),
                round: GameFixture.round(id: roundID, state: .guessing, drawer: GameFixture.me, hasDrawing: true)
            ),
            ownerUserID: GameFixture.me
        )
        await viewModel.reload()
        #expect(viewModel.drawingSendState == .nothingWaiting)
        #expect(viewModel.sentStatus == .notSeen)
    }

    @Test func aDraftSurvivesAndIsRestoredWhenTheRoundOpensAgain() async throws {
        let state = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.partner),
            round: GameFixture.round(state: .drawing, drawer: GameFixture.me)
        )
        let env = environment(state)
        env.drawingStore.saveDraft(
            GameFixture.umbrella().dataRepresentation(),
            ownerUserID: GameFixture.me,
            roundID: GameFixture.roundID
        )
        let viewModel = env.viewModel()
        await viewModel.reload()

        #expect(viewModel.phase == .drawing)
        #expect(viewModel.board.drawing.strokes.count == 3)
        viewModel.board.canvasDidLayout(side: 320)
        viewModel.saveDraftNow()
        #expect(env.drawingStore.draft(ownerUserID: GameFixture.me, roundID: GameFixture.roundID) != nil)
    }

    // MARK: Guessing

    @Test func firstLetterDuringWrongGuessFeedbackStartsTheNextAttempt() async throws {
        let env = environment(guessing)
        let viewModel = env.viewModel()
        await viewModel.reload()

        try type("allerbmu", into: viewModel)
        #expect(viewModel.isShowingWrongGuess)
        let next = try #require(viewModel.tiles.first { !viewModel.slots.placedTileIDs.contains($0.id) })
        viewModel.placeTile(next)

        #expect(viewModel.slots.placedTileIDs == [next.id])
        #expect(viewModel.wrongGuessCount == 1)
        #expect(!viewModel.isShowingWrongGuess)
    }

    @Test func aCorrectGuessIsKnownAtOnceAndQueuedForTheServer() async throws {
        let env = environment(guessing)
        let viewModel = env.viewModel()
        await viewModel.reload()

        try type("umbrella", into: viewModel)
        let queued = await waitUntil { viewModel.phase == .reveal }

        #expect(queued)
        #expect(viewModel.solvedCount == 1)
        #expect(viewModel.reveal?.outcome == .iSolvedIt)
        #expect(viewModel.reveal?.isConfirmed == false)
        let guess = try JSONDecoder().decode(
            GameGuessPayload.self,
            from: try #require(await env.queued(.submitGameGuess).first?.requestData)
        )
        #expect(guess.guess == "umbrella")
        #expect(guess.isCorrect)
        // Until the server answers, the reveal shows the bonus the phone claimed.
        #expect(viewModel.reveal?.speedBonus == guess.speedBonus)
    }
    @Test func showMeEndsTheRoundAsMissedWithoutWaitingForTheNetwork() async {
        let env = environment(guessing)
        let viewModel = env.viewModel()
        await viewModel.reload()

        await viewModel.giveUp()

        #expect(viewModel.phase == .reveal)
        #expect(viewModel.reveal?.outcome == .iGaveUp)
        #expect(viewModel.reveal?.word == "umbrella")
        #expect(await env.queued(.giveUpGameRound).count == 1)
    }
}
