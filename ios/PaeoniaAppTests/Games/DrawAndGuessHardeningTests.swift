import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

/// Drawings must never be lost, also when their screen went away or a guess was refused.
@MainActor
struct DrawAndGuessHardeningTests {
    private var myDrawing: RemoteDrawAndGuessState {
        GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.me),
            round: GameFixture.round(state: .drawing, drawer: GameFixture.me)
        )
    }

    private func queuedDrawings(_ env: GamesTestEnvironment) async -> [PKDrawing] {
        await env.queued(.submitGameDrawing).compactMap { snapshot in
            snapshot.requestData
                .flatMap { try? JSONDecoder().decode(GameSubmitDrawingPayload.self, from: $0) }
                .flatMap { try? PKDrawing(data: $0.drawingData) }
        }
    }

    // MARK: The drawer's drawing is never lost

    @Test func aDrawingQueuedBeforeARestartComesBackToTheCanvasWhenItIsRefused() async throws {
        let env = GamesTestEnvironment(state: myDrawing)
        let umbrella = GameFixture.umbrella().dataRepresentation()
        let payload = GameSubmitDrawingPayload(
            gameID: GameFixture.gameID,
            roundID: GameFixture.roundID,
            coupleID: DeveloperScenarioFixture.coupleID,
            drawingData: umbrella,
            reserveOperation: SyncClientOperation(clientID: UUID(), clientSequence: 2),
            finalizeOperation: SyncClientOperation(clientID: UUID(), clientSequence: 3)
        )
        let operation = SyncClientOperation(clientID: UUID(), clientSequence: 1)
        try await env.pending.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: GameFixture.me,
                operation: operation,
                operationKind: .submitGameDrawing,
                idempotencyScope: "games",
                requestData: try JSONEncoder().encode(payload)
            )
        )
        let viewModel = env.viewModel()

        await viewModel.reload()
        #expect(viewModel.phase == .waitingForGuess)
        #expect(viewModel.board.drawing.strokes.count == 3)

        // The server refuses it for good. The handler puts it back as the draft.
        env.drawingStore.saveDraft(umbrella, ownerUserID: GameFixture.me, roundID: GameFixture.roundID)
        try await env.pending.markTerminalFailure(
            clientOperationID: operation.id,
            errorDescription: "refused",
            at: Date()
        )
        await viewModel.reload()

        #expect(viewModel.phase == .drawing)
        #expect(viewModel.board.drawing.strokes.count == 3)
        // Leaving the screen keeps it.
        viewModel.saveDraftNow()
        #expect(env.drawingStore.draft(ownerUserID: GameFixture.me, roundID: GameFixture.roundID) != nil)
    }

    @Test func doneSendsALateEraserChangeTheCanvasDidNotReport() async {
        let env = GamesTestEnvironment(state: myDrawing)
        let viewModel = env.viewModel()
        await viewModel.reload()
        let umbrella = GameFixture.umbrella()
        let board = viewModel.board
        board.canvasDidLayout(side: GameCanvas.canonicalSide)
        board.updateDrawing(umbrella)
        let canvas = PKCanvasView()
        board.bindCanvasView(canvas)
        board.canvasDidApplyDrawing(revision: board.drawingRevision)
        // The pixel eraser took a stroke away without telling the board.
        canvas.drawing = PKDrawing(strokes: Array(umbrella.strokes.prefix(2)))

        await viewModel.finishDrawing()

        #expect(await queuedDrawings(env).first?.strokes.count == 2)
    }

    @Test func aFailedFirstLookRetryKeepsTheFirstLookTime() async throws {
        let env = GamesTestEnvironment(state: GameFixture.guessing)
        let clock = SimClock(start: GameFixture.now)
        var dependencies = env.dependencies()
        dependencies.now = { clock.now }
        let viewModel = DrawAndGuessViewModel(
            dependencies: dependencies,
            participants: GameFixture.participants,
            heartbeatInterval: .seconds(3_600),
            tickInterval: .seconds(3_600)
        )
        env.gateway.fail("markSeen")
        func failedLooks() -> Int { env.gateway.calls.count { $0 == "markSeen" } }

        await viewModel.reload()
        let firstFailed = await waitUntil {
            failedLooks() == 1 && !viewModel.markedSeenRoundIDs.contains(GameFixture.roundID)
        }
        #expect(firstFailed)

        clock.advance(60)
        viewModel.recompute()
        _ = await waitUntil { failedLooks() == 2 }

        #expect(viewModel.speedBonusClaim(at: clock.now).solveMs == 60_000)
    }
}

/// The live room after a drop, where a canvas left over from before it is not
/// trusted, and a screen that went away or into the background.
@MainActor
struct DrawAndGuessLiveAndLifecycleTests {
    @Test func aLiveCanvasCountsOnlyOnceASnapshotCaughtItUp() {
        let (room, connection) = makeOfflineLiveRoom()
        connection.onMessage?(WidgetLiveMessage(type: .welcome, id: "me", peers: 1))
        connection.onMessage?(WidgetLiveMessage(type: .hello, from: "partner", role: "drawing"))
        #expect(!room.isPartnerCanvasCaughtUp)

        sendPartnerCanvasSnapshot(on: connection)
        #expect(room.isPartnerCanvasCaughtUp)

        // The partner comes back on a new socket after a drop the relay never saw.
        connection.onMessage?(WidgetLiveMessage(type: .joined))
        #expect(!room.isPartnerCanvasCaughtUp)
        #expect(room.partnerCanvasDrawing?.strokes.isEmpty == false)

        sendPartnerCanvasSnapshot(on: connection)
        #expect(room.isPartnerCanvasCaughtUp)
    }

    @Test func aGuesserWhoseLiveCanvasIsFromBeforeADropDownloadsTheSentDrawing() async {
        let drawingState = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.me),
            round: GameFixture.round(state: .drawing, drawer: GameFixture.partner)
        )
        let env = GamesTestEnvironment(state: drawingState)
        let (room, connection) = makeOfflineLiveRoom()
        let viewModel = env.viewModel(live: room)
        await viewModel.reload()
        connection.onMessage?(WidgetLiveMessage(type: .welcome, id: "me", peers: 1))
        connection.onMessage?(WidgetLiveMessage(type: .hello, from: "partner", role: "drawing"))
        sendPartnerCanvasSnapshot(on: connection)
        viewModel.recompute()
        #expect(viewModel.phase == .watchingLive)

        // The drawer drops and comes back. Their canvas never answers, and they press Done.
        connection.onMessage?(WidgetLiveMessage(type: .joined))
        connection.onMessage?(WidgetLiveMessage(type: .hello, from: "partner-again", role: "drawing"))
        await env.cache.saveState(GameFixture.guessing, ownerUserID: GameFixture.me)
        await viewModel.reload()

        let ready = await waitUntil { viewModel.isReplayReady }
        #expect(ready)
        #expect(env.transfer.downloads == [GameFixture.assetID])
    }

    // MARK: A screen that went away

    @Test func aRefreshThatAnswersAfterTheScreenClosedStartsNoDownload() async {
        let waiting = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.partner),
            round: GameFixture.round(state: .drawing, drawer: GameFixture.partner)
        )
        let env = GamesTestEnvironment(state: waiting)
        let viewModel = env.viewModel()
        await viewModel.start()
        viewModel.stop()

        env.gateway.setStateToLoad(GameFixture.guessing)
        await viewModel.refresh()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(env.transfer.downloads.isEmpty)
        #expect(env.gateway.seenRounds.isEmpty)
    }

    @Test func aDrawingThatAppearsInTheBackgroundIsFetchedWhenTheScreenComesBack() async {
        let waiting = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.partner),
            round: GameFixture.round(state: .drawing, drawer: GameFixture.partner)
        )
        let env = GamesTestEnvironment(state: waiting)
        let viewModel = env.viewModel()
        await viewModel.start()
        viewModel.scenePhaseChanged(isActive: false)

        await env.cache.saveState(GameFixture.guessing, ownerUserID: GameFixture.me)
        await viewModel.reload()
        try? await Task.sleep(for: .milliseconds(50))
        #expect(env.transfer.downloads.isEmpty)

        viewModel.scenePhaseChanged(isActive: true)
        let fetched = await waitUntil { env.transfer.downloads == [GameFixture.assetID] }
        #expect(fetched)
        viewModel.stop()
    }

    /// The speed bonus counts from the first look, so a drawing behind the App Lock is not looked at.
    @Test func aDrawingBehindTheAppLockIsSeenOnlyAfterTheUnlock() async {
        let lock = AppLockTestFixture(enabled: true)
        let env = GamesTestEnvironment(state: GameFixture.guessing)
        let viewModel = env.viewModel(lock: lock.model)
        await viewModel.start()
        await lock.model.unlock()
        #expect(await waitUntil { viewModel.replayTimeline != nil })
        try? await Task.sleep(for: .milliseconds(50))
        #expect(lock.model.isLocked)
        #expect(env.gateway.seenRounds.isEmpty)
        #expect(!viewModel.isReplayReady)

        lock.authenticator.result = .success
        await lock.model.unlock()
        viewModel.recompute()
        let seen = await waitUntil { env.gateway.seenRounds.count == 1 }
        #expect(seen)
        #expect(await waitUntil { viewModel.isReplayReady })
        viewModel.stop()
    }
}
