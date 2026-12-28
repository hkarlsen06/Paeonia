import Foundation
import Testing
@testable import PaeoniaApp

/// A run that tries every write, as when the retry delay has passed. The tests
/// would otherwise wait out the delays in real time.
private func triesEveryWriteContext(_ store: any PendingSyncOperationPersisting) -> SyncContext {
    SyncContext(
        session: SyncSession(userID: GameFixture.me),
        reason: .manualRefresh,
        pendingOperationStore: store
    )
}

/// A guess the server keeps refusing used to stay in the queue forever. The
/// phone then showed "saved on this phone" while it was online, and a give up
/// behind it never left either. These tests run the real drain, the way the
/// first two-phone test hit it: the hosted server had not learned the speed
/// bonus fields yet, so it answered a correct guess with a bare "Server Error"
/// and took the wrong guesses before it.
@MainActor
struct GamesStuckMoveTests {
    private let environment = GamesTestEnvironment(
        state: GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .guessing, turn: GameFixture.me),
            round: GameFixture.round(state: .guessing, drawer: GameFixture.partner, hasDrawing: true),
            choices: GameFixture.choices
        )
    )
    private let clientID = UUID()

    init() {
        // The server answers the read that follows each move it takes.
        environment.gateway.setStateToLoad(
            GameFixture.state(
                settings: GameFixture.settings(),
                game: GameFixture.game(state: .guessing, turn: GameFixture.me),
                round: GameFixture.round(state: .guessing, drawer: GameFixture.partner, hasDrawing: true),
                choices: GameFixture.choices
            )
        )
    }
    private let serverError = PaeoniaConvexError.server(
        code: nil,
        message: "[Request ID: 245c8d4539293d42] Server Error"
    )

    private var drain: PendingSyncOperationDrainStream {
        PendingSyncOperationDrainStream(handlers: [
            SubmitGameGuessPendingOperationHandler(gateway: environment.gateway, cache: environment.cache),
            GiveUpGameRoundPendingOperationHandler(gateway: environment.gateway, cache: environment.cache),
        ])
    }

    private func enqueue(_ kind: SyncPendingOperationKind, _ payload: some Encodable, sequence: Int64) async throws {
        try await environment.pending.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: GameFixture.me,
                operation: SyncClientOperation(
                    clientID: clientID,
                    clientSequence: sequence,
                    localCreatedAt: GameFixture.now
                ),
                operationKind: kind,
                idempotencyScope: "games",
                requestData: try JSONEncoder().encode(payload)
            )
        )
    }

    private func queueWrongThenCorrectGuess() async throws {
        let wrong = GameGuessPayload(
            id: UUID(),
            roundID: GameFixture.roundID,
            guess: "cat",
            isCorrect: false,
            createdAt: GameFixture.now
        )
        let correct = GameGuessPayload(
            id: UUID(),
            roundID: GameFixture.roundID,
            guess: "umbrella",
            isCorrect: true,
            createdAt: GameFixture.now,
            speedBonus: 2,
            solveMs: 4_000
        )
        try await enqueue(.submitGameGuess, wrong, sequence: 1)
        try await enqueue(.submitGameGuess, correct, sequence: 2)
    }

    private func runDrain() async throws {
        try await drain.push(context: triesEveryWriteContext(environment.pending))
    }

    private func pendingWork() async throws -> DrawAndGuessPendingWork {
        try #require(await DrawAndGuessPendingWork.load(from: environment.pending, ownerUserID: GameFixture.me))
    }

    private func phase(_ work: DrawAndGuessPendingWork) -> DrawAndGuessPhase {
        DrawAndGuessResolver(userID: GameFixture.me).resolve(
            state: GameFixture.state(
                settings: GameFixture.settings(),
                game: GameFixture.game(state: .guessing, turn: GameFixture.me),
                round: GameFixture.round(
                    state: .guessing,
                    drawer: GameFixture.partner,
                    hasDrawing: true,
                    resultSeenBy: [GameFixture.me]
                )
            ),
            pending: work,
            isPartnerDrawingLive: false
        ).phase
    }

    @Test func aCorrectGuessTheServerKeepsRefusingIsDroppedAndTheRoundStaysPlayable() async throws {
        environment.gateway.setGuessError(serverError, whenClaiming: true)
        try await queueWrongThenCorrectGuess()

        // The wrong guess lands. The correct one is refused and the phone
        // keeps it for now, and says it could not send it.
        try await runDrain()
        try await runDrain()
        let waiting = try await pendingWork()
        #expect(environment.gateway.guesses == ["cat"])
        #expect(waiting.guesses.map(\.guess) == ["umbrella"])
        #expect(waiting.lastSendFailedWhileOnline)
        #expect(phase(waiting) == .waitingToSync)

        // The third refusal ends it.
        try await runDrain()
        let after = try await pendingWork()
        #expect(after.isEmpty)
        #expect(phase(after) == .guessing)
        #expect(await environment.queued(.submitGameGuess).isEmpty)
        #expect(await environment.cache.takeNotices(ownerUserID: GameFixture.me) == [.moveRejected])
    }

    @Test func aGiveUpBehindTheRefusedGuessGoesOutOnceTheGuessIsDropped() async throws {
        environment.gateway.setGuessError(serverError)
        let correct = GameGuessPayload(
            id: UUID(),
            roundID: GameFixture.roundID,
            guess: "umbrella",
            isCorrect: true,
            createdAt: GameFixture.now
        )
        try await enqueue(.submitGameGuess, correct, sequence: 1)
        try await enqueue(
            .giveUpGameRound,
            GameGiveUpPayload(roundID: GameFixture.roundID, createdAt: GameFixture.now),
            sequence: 2
        )

        try await runDrain()
        try await runDrain()
        #expect(await environment.queued(.giveUpGameRound).count == 1)
        try await runDrain()

        #expect(await environment.queued(.submitGameGuess).isEmpty)
        #expect(await environment.queued(.giveUpGameRound).isEmpty)
        #expect(environment.gateway.calls.contains("giveUp"))
    }

    @Test func aLostConnectionNeverDropsAMove() async throws {
        environment.gateway.fail("guess")
        try await queueWrongThenCorrectGuess()

        for _ in 0..<6 {
            try await runDrain()
        }

        let work = try await pendingWork()
        #expect(work.guesses.count == 2)
    }

    @Test func aSignInOrAccessRefusalKeepsRetrying() async throws {
        environment.gateway.setGuessError(.server(code: "42501", message: "active entitled game access is required"))
        try await queueWrongThenCorrectGuess()

        for _ in 0..<6 {
            try await runDrain()
        }

        #expect(try await pendingWork().guesses.count == 2)
        #expect(await environment.cache.takeNotices(ownerUserID: GameFixture.me).isEmpty)
    }

    @Test func anOfflineFailureIsNotCountedAsAFailureWhileOnline() throws {
        #expect(!snapshot(failedWith: PendingSyncFailure(URLError(.notConnectedToInternet))).failedWhileOnline)
        #expect(!snapshot(failedWith: .retryLater).failedWhileOnline)
        #expect(snapshot(failedWith: PendingSyncFailure(serverError)).failedWhileOnline)
        // A timeout can happen on a working connection, so it is not called offline.
        #expect(snapshot(failedWith: PendingSyncFailure(URLError(.timedOut))).failedWhileOnline)
        #expect(!snapshot(failedWith: nil).failedWhileOnline)
    }

    /// The server took a guess, but the read after it failed. The guess stayed
    /// queued until the next sync a minute or more later, and the screen said
    /// "Saved on this phone" all that time. It now tries again within seconds.
    /// Offline, the replay itself fails and waits the usual time.
    @Test func aMoveWhoseReadBackFailedIsTriedAgainWithinSeconds() async throws {
        environment.gateway.fail("load")
        let wrong = GameGuessPayload(
            id: UUID(),
            roundID: GameFixture.roundID,
            guess: "cat",
            isCorrect: false,
            createdAt: GameFixture.now
        )
        try await enqueue(.submitGameGuess, wrong, sequence: 1)

        let firstTry = Date()
        try await runDrain()
        #expect(environment.gateway.guesses == ["cat"])
        #expect(await environment.queued(.submitGameGuess).count == 1)
        let soon = try #require(try await environment.pending.nextPendingOperationDate(
            ownerUserID: GameFixture.me,
            now: firstTry
        ))
        #expect(soon.timeIntervalSince(firstTry) <= 5)

        let accepted = try #require(await environment.queued(.submitGameGuess).first)
        environment.gateway.fail("guess", with: URLError(.notConnectedToInternet))
        let offlineTry = Date()
        try await runDrain()
        let later = try #require(try await environment.pending.nextPendingOperationDate(
            ownerUserID: GameFixture.me,
            now: offlineTry
        ))
        #expect(later.timeIntervalSince(offlineTry) >= 30)
        let retry = try #require(await environment.queued(.submitGameGuess).first)
        #expect(retry.lastFailureKind == .offline)
        #expect(retry.operation == accepted.operation)
        #expect(retry.requestData == accepted.requestData)

        environment.gateway.unfail("guess")
        environment.gateway.unfail("load")
        try await runDrain()
        #expect(await environment.queued(.submitGameGuess).isEmpty)
    }

    private func snapshot(failedWith failure: PendingSyncFailure?) -> PendingSyncOperationSnapshot {
        PendingSyncOperationSnapshot(
            ownerUserID: GameFixture.me,
            operation: SyncClientOperation(clientID: clientID, clientSequence: 1),
            operationKind: .submitGameGuess,
            idempotencyScope: "games",
            requestHash: nil,
            requestData: nil,
            status: .failedRetryable,
            attemptCount: 1,
            lastAttemptAt: nil,
            nextRetryAt: nil,
            lastError: failure?.description,
            lastFailureKind: failure?.kind,
            completedAt: nil
        )
    }
}

/// "Try again" on a move the server could not take, with the app's own queue and sync. A Story failed
/// too, and both wait out a delay of at least half an hour.
@MainActor
struct GamesTryAgainTests {
    private static let brokenServer = PaeoniaConvexError.http(status: 503, body: "")
    private static let tooManyRequests = PaeoniaConvexError.server(
        code: PaeoniaConvexError.tooManyRequestsCode, message: "too many requests"
    )
    private let story = RetryThenSucceedPendingOperationHandler(operationKind: .postStory)

    /// The app's sync, after a run in which every write that waits has failed.
    private func syncThatFailed(
        _ handler: some PendingSyncOperationHandling, _ queue: InMemoryPendingSyncOperationRepository
    ) async throws -> PaeoniaSyncService {
        try await queue.enqueue(queuedGameWrite(.postStory, "story", sequence: 9, scope: "story"))
        let policy = PendingSyncOperationRetryPolicy(baseDelaySeconds: 3_600, maximumDelaySeconds: 3_600)
        let service = PaeoniaSyncService(
            streams: [PendingSyncOperationDrainStream(handlers: [handler, story], retryPolicy: policy)],
            stateStore: InMemorySyncStateRepository(), pendingOperationStore: queue
        )
        await service.configure(session: SyncSession(userID: GameFixture.me))
        _ = await service.runOnce(reason: .localChange)
        #expect(await story.sendCount == 1)
        return service
    }

    private func mindMeld(
        failing error: PaeoniaConvexError
    ) async throws -> (environment: MindMeldTestEnvironment, viewModel: MindMeldViewModel) {
        let fixtures = MindMeldFixtures()
        let round = fixtures.open(1)
        let game = fixtures.game(rounds: [round])
        let environment = fixtures.environment(game)
        environment.gateway.setLockError(error)
        let word = MindMeldLockPayload(roundID: round.id, gameID: game.id, word: "fish", createdAt: GameFixture.now)
        try await environment.enqueue(.lockMindMeldWord, word, sequence: 1)
        let service = try await syncThatFailed(
            LockMindMeldWordPendingOperationHandler(gateway: environment.gateway, cache: environment.cache),
            environment.pending
        )
        let viewModel = environment.viewModel()
        viewModel.setLocalChangeSyncHandler { _ = await service.runOnce(reason: .localChange) }
        await viewModel.reload()
        environment.gateway.setLockError(nil)
        return (environment, viewModel)
    }

    @Test func aWordInMindMeldGoesAtOnceAndTheStoryStillWaits() async throws {
        let (environment, viewModel) = try await mindMeld(failing: Self.brokenServer)
        try #require(viewModel.sendState == .failing)

        await viewModel.retrySend()

        #expect(environment.gateway.locks.map(\.word) == ["fish"])
        #expect(viewModel.sendState == .nothingWaiting)
        #expect(await story.sendCount == 1)
    }

    /// The server asked for a wait, so the screen offers no retry, and one that came anyway sends nothing.
    @Test func aMoveTheServerAskedToWaitStillWaits() async throws {
        let (environment, viewModel) = try await mindMeld(failing: Self.tooManyRequests)
        #expect(viewModel.sendState == .heldOnPhone)

        await viewModel.retrySend()

        #expect(environment.gateway.locks.isEmpty)
        #expect(await environment.queued(.lockMindMeldWord).count == 1)
    }

    /// The second guess never reached the server, because it waits for the first.
    @Test func guessesInDrawAndGuessGoAtOnceAndTheStoryStillWaits() async throws {
        let state = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .guessing, turn: GameFixture.me),
            round: GameFixture.round(state: .guessing, drawer: GameFixture.partner, hasDrawing: true),
            choices: GameFixture.choices
        )
        let environment = GamesTestEnvironment(state: state)
        environment.gateway.setStateToLoad(state)
        environment.gateway.setGuessError(Self.brokenServer)
        for (sequence, word) in [(1, "cat"), (2, "umbrella")] {
            let guess = GameGuessPayload(
                id: UUID(), roundID: GameFixture.roundID, guess: word, isCorrect: word == "umbrella",
                createdAt: GameFixture.now
            )
            let write = try queuedGameWrite(.submitGameGuess, guess, sequence: Int64(sequence), scope: "games")
            try await environment.pending.enqueue(write)
        }
        let service = try await syncThatFailed(
            SubmitGameGuessPendingOperationHandler(gateway: environment.gateway, cache: environment.cache),
            environment.pending
        )
        let viewModel = environment.viewModel()
        viewModel.setLocalChangeSyncHandler { _ = await service.runOnce(reason: .localChange) }
        await viewModel.reload()
        try #require(viewModel.sendState == .failing)
        environment.gateway.setGuessError(nil)

        await viewModel.retrySending()

        #expect(environment.gateway.guesses == ["cat", "umbrella"])
        #expect(await story.sendCount == 1)
    }
}
