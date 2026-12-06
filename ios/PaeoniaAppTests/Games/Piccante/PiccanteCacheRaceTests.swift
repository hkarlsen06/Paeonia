import Foundation
import Testing
@testable import PaeoniaApp

/// A one-shot read of Piccante must not undo a write the live feed made while it ran.
@MainActor
struct PiccanteCacheRaceTests {
    private let live = DeveloperPiccanteFixture.state(for: .piccanteBiting)

    private func temporaryCache() -> (PiccanteCache, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (PiccanteCache(directoryURL: directory), directory)
    }

    @Test func aHubReadFromBeforeTheFirstGameNeverHidesIt() async throws {
        let (cache, directory) = temporaryCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        var noGame = live
        noGame.game = nil
        var dependencies = GamesTestEnvironment(state: nil).dependencies()
        dependencies.piccanteCache = cache
        dependencies.piccanteGateway = LiveWriteDuringReadGateway(cache: cache, live: live, read: noGame)
        let hub = PiccanteHubModel(dependencies: dependencies)
        hub.configure(participants: GameParticipants(
            currentUserID: live.userID, coupleID: live.coupleID, partnerName: "Robin"))

        await hub.refresh()

        #expect(await cache.document(ownerUserID: live.userID).state == live)
        #expect(hub.state == live)
    }

    @Test func aReadAfterARefusalFromBeforeANewDataEpochNeverOverwritesIt() async throws {
        let (cache, directory) = temporaryCache()
        defer { try? FileManager.default.removeItem(at: directory) }
        let oldEpoch = RemotePiccanteState(
            userID: live.userID, coupleID: live.coupleID, partnerUserID: live.partnerUserID,
            dataEpoch: live.dataEpoch + "-old", game: live.game, unseenResult: live.unseenResult)
        await cache.saveState(oldEpoch, ownerUserID: live.userID)
        var staleRead = oldEpoch
        staleRead.game?.version += 1
        let game = try #require(live.game)
        let bite = PiccanteMove(action: .bite, gameID: game.id, gameNumber: game.gameNumber,
                                expectedVersion: game.version, tile: 6)
        let handler = PiccantePendingOperationHandler(
            operationKind: .piccanteBite,
            gateway: LiveWriteDuringReadGateway(cache: cache, live: live, read: staleRead), cache: cache)

        _ = try await handler.send(
            snapshot(.piccanteBite, bite, owner: live.userID),
            context: syncContext(InMemoryPendingSyncOperationRepository()))

        #expect(await cache.document(ownerUserID: live.userID).state == live)
    }
}

/// Answers a read with `read`, after the live feed saved `live` while the read was on its way.
private struct LiveWriteDuringReadGateway: PiccanteGateway {
    let cache: any PiccanteCaching
    let live: RemotePiccanteState
    let read: RemotePiccanteState
    func samplePiccanteClock() -> Date { Date() }
    func loadPiccante() async -> RemotePiccanteState {
        await cache.saveState(live, ownerUserID: live.userID)
        return read
    }
    func ensurePiccante() -> RemotePiccanteState { read }
    func sendPiccante(_ move: PiccanteMove, operation: SyncClientOperation) throws -> RemotePiccanteState {
        throw PaeoniaConvexError.server(code: "40001", message: "the game has changed")
    }
}
