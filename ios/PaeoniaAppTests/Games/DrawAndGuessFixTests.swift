import Foundation
import PencilKit
import Testing
@testable import PaeoniaApp

/// A download that waits until the test lets it finish, like a slow connection.
private final class GatedDrawingTransfer: GameDrawingTransferring, @unchecked Sendable {
    private let lock = NSLock()
    private var continuations: [CheckedContinuation<Void, Never>] = []
    private var isOpen = false
    private var started = 0
    private var replacement: UUID?

    var startedCount: Int { lock.withLock { started } }

    func cacheID(for mediaAssetID: UUID, use _: GameDrawingUse) -> UUID? {
        lock.withLock { replacement ?? mediaAssetID }
    }

    func open(replacingCacheKeyWith newKey: UUID? = nil) {
        let waiting = lock.withLock {
            replacement = newKey
            isOpen = true
            defer { continuations = [] }
            return continuations
        }
        waiting.forEach { $0.resume() }
    }

    func uploadDrawing(
        _: Data,
        parent _: GameUploadParent,
        coupleID _: UUID,
        reserveOperation _: SyncClientOperation,
        finalizeOperation _: SyncClientOperation
    ) async throws -> UUID { // swiftlint:disable:this async_without_await
        GameFixture.assetID
    }

    func downloadDrawing(mediaAssetID _: UUID, use _: GameDrawingUse) async throws -> Data {
        lock.withLock { started += 1 }
        await withCheckedContinuation { continuation in
            let resumeNow = lock.withLock {
                if isOpen { return true }
                continuations.append(continuation)
                return false
            }
            if resumeNow { continuation.resume() }
        }
        return await MainActor.run { GameFixture.umbrella().dataRepresentation() }
    }
}

/// Fixes in how the Draw & Guess view model starts, loads drawings and shows results.
@MainActor
struct DrawAndGuessFixTests {
    private func environment(_ state: RemoteDrawAndGuessState) -> GamesTestEnvironment {
        GamesTestEnvironment(state: state)
    }

    private var guessing: RemoteDrawAndGuessState {
        GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .guessing, turn: GameFixture.me),
            round: GameFixture.round(state: .guessing, drawer: GameFixture.partner, hasDrawing: true)
        )
    }

    // MARK: Startup

    @Test func aStartThatIsCancelledWhileReadingTheCacheOpensNothing() async {
        let env = environment(guessing)
        let viewModel = env.viewModel()

        let start = Task { await viewModel.start() }
        start.cancel()
        await start.value
        try? await Task.sleep(for: .milliseconds(100))

        #expect(!env.gateway.presence.contains(true))
        #expect(!env.gateway.calls.contains("load"))
    }

    // MARK: Drawing downloads

    @Test func closingHistoryOrPurgingDuringADownloadCannotPutTheDrawingBack() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let stores: [any GameDrawingStoring] = [
            InMemoryGameDrawingStore(),
            FileGameDrawingStore(directoryURL: directory, encryption: try EncryptionFixture.makePair().alice)
        ]
        for store in stores {
            for scope: LocalPrivacyPurgeScope? in [.relationshipAccessHidden, .departingUser, nil] {
                let asset = UUID()
                let transfer = GatedDrawingTransfer()
                let history = GameHistoryDrawings(store: store, transfer: transfer)
                let use = GameDrawingUse.drawAndGuess(roundID: UUID(), drawerID: UUID())
                let pending = Task { await history.data(for: asset, use: use) }
                let started = await waitUntil { transfer.startedCount == 1 }
                #expect(started)
                if let scope { store.purge(for: scope) } else { pending.cancel() }
                transfer.open()
                let result = await pending.value
                #expect(result == nil)
                #expect(store.downloadedDrawing(mediaAssetID: asset) == nil)

                // A new read after the interruption is eligible for offline storage again.
                let retry = await history.data(for: asset, use: use)
                #expect(retry != nil)
                #expect(store.downloadedDrawing(mediaAssetID: asset) == retry)
            }
        }
    }

    private struct GatedSetup {
        let viewModel: DrawAndGuessViewModel
        let env: GamesTestEnvironment
        let transfer: GatedDrawingTransfer
    }

    private func viewModelWithGatedDownload() -> GatedSetup {
        let env = environment(guessing)
        let transfer = GatedDrawingTransfer()
        var dependencies = env.dependencies()
        dependencies.drawingTransfer = transfer
        let viewModel = DrawAndGuessViewModel(
            dependencies: dependencies,
            participants: GameFixture.participants,
            heartbeatInterval: .seconds(3_600),
            tickInterval: .seconds(3_600)
        )
        return GatedSetup(viewModel: viewModel, env: env, transfer: transfer)
    }

    @Test func aDownloadThatFinishesAfterTheScreenClosedWritesNoFile() async {
        let setup = viewModelWithGatedDownload()
        let (viewModel, env, transfer) = (setup.viewModel, setup.env, setup.transfer)
        await viewModel.start()
        let started = await waitUntil { transfer.startedCount == 1 }
        #expect(started)

        viewModel.stop()
        transfer.open()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(env.drawingStore.downloadedDrawing(mediaAssetID: GameFixture.assetID) == nil)
        #expect(!viewModel.isLoadingDrawing)
    }

    @Test func aDownloadThatFinishesAfterAnotherPersonSignedInWritesNoFile() async {
        let setup = viewModelWithGatedDownload()
        let (viewModel, env, transfer) = (setup.viewModel, setup.env, setup.transfer)
        await viewModel.reload()
        let started = await waitUntil { transfer.startedCount == 1 }
        #expect(started)

        viewModel.configure(participants: GameParticipants(currentUserID: UUID(), coupleID: UUID()))
        transfer.open()
        try? await Task.sleep(for: .milliseconds(100))

        #expect(env.drawingStore.downloadedDrawing(mediaAssetID: GameFixture.assetID) == nil)
    }

    @Test func aDownloadThatStaysOpenIsKeptForOffline() async {
        let setup = viewModelWithGatedDownload()
        let (viewModel, env, transfer) = (setup.viewModel, setup.env, setup.transfer)
        await viewModel.reload()
        _ = await waitUntil { transfer.startedCount == 1 }

        transfer.open()
        let loaded = await waitUntil { viewModel.isReplayReady }

        #expect(loaded)
        #expect(env.drawingStore.downloadedDrawing(mediaAssetID: GameFixture.assetID) != nil)
    }

    @Test func aLateDrawingCannotStartAReplayOrSeedTheNewSession() async {
        let setup = viewModelWithGatedDownload()
        let (model, env, transfer) = (setup.viewModel, setup.env, setup.transfer)
        await model.reload()
        #expect(await waitUntil { transfer.startedCount == 1 })
        let replacement = UUID()
        transfer.open(replacingCacheKeyWith: replacement)
        #expect(await waitUntil { !model.isLoadingDrawing })
        #expect(model.drawingLoadFailed)
        #expect(!model.isReplayReady)
        #expect(env.drawingStore.downloadedDrawing(mediaAssetID: GameFixture.assetID) == nil)
        #expect(env.drawingStore.downloadedDrawing(mediaAssetID: replacement) == nil)
        model.retryLoadingDrawing()
        #expect(await waitUntil { model.isReplayReady })
        #expect(env.drawingStore.downloadedDrawing(mediaAssetID: replacement) != nil)
    }

    // MARK: A refused word

    @Test func theNextRoundStartsWithTheDrawingMadeForTheRefusedWord() async {
        let nextRound = UUID()
        let state = GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.partner, roundID: nextRound),
            round: GameFixture.round(id: nextRound, state: .drawing, drawer: GameFixture.me)
        )
        let env = environment(state)
        env.drawingStore.saveRescuedDrawing(GameFixture.umbrella().dataRepresentation(), ownerUserID: GameFixture.me)
        let viewModel = env.viewModel()

        await viewModel.reload()

        #expect(viewModel.phase == .drawing)
        #expect(viewModel.board.drawing.strokes.count == 3)
        // It is this round's draft now, so closing the app does not lose it.
        #expect(env.drawingStore.draft(ownerUserID: GameFixture.me, roundID: nextRound) != nil)
        #expect(env.drawingStore.rescuedDrawing(ownerUserID: GameFixture.me) == nil)
    }

    // MARK: Unseen results

    private func awayState(oldRoundID: UUID, seenBy: Set<UUID> = []) -> RemoteDrawAndGuessState {
        let nextRound = UUID()
        return GameFixture.state(
            settings: GameFixture.settings(),
            game: GameFixture.game(state: .drawing, turn: GameFixture.me, roundID: nextRound),
            round: GameFixture.round(id: nextRound, state: .drawing, drawer: GameFixture.partner),
            recentRounds: [
                GameFixture.round(
                    id: oldRoundID,
                    state: .solved,
                    drawer: GameFixture.me,
                    hasDrawing: true,
                    attempts: [("cat", false), ("umbrella", true)],
                    solveMs: 18_000,
                    resultSeenBy: seenBy
                ),
            ]
        )
    }

    @Test func aResultTheDrawerHasNotSeenComesBeforeTheRoundThatFollowedIt() {
        let oldRound = UUID()
        let resolver = DrawAndGuessResolver(userID: GameFixture.me)

        let unseen = resolver.resolve(
            state: awayState(oldRoundID: oldRound),
            pending: .none,
            isPartnerDrawingLive: false
        )
        let seen = resolver.resolve(
            state: awayState(oldRoundID: oldRound, seenBy: [GameFixture.me]),
            pending: .none,
            isPartnerDrawingLive: false
        )

        #expect(unseen.phase == .reveal)
        #expect(unseen.round?.id == oldRound)
        #expect(seen.phase == .waitingForDrawing)
        #expect(seen.round?.id != oldRound)
    }
}
