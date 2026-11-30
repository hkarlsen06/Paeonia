import Foundation
import Testing
@testable import PaeoniaApp

/// A gateway whose "here" writes wait until the test lets them finish, so a
/// test can put a heartbeat on its way when the screen closes, and whose leaving
/// writes can fail, as on a dropped connection.
private final class HeldPresenceGateway: GamesGateway, @unchecked Sendable {
    struct Unused: Error {}
    struct Dropped: Error {}

    private let lock = NSLock()
    private var startedWrites: [Bool] = []
    private var finishedWrites: [Bool] = []
    private var isReleased = false
    private var leavesToDrop = 0

    var started: [Bool] { lock.withLock { startedWrites } }
    var finished: [Bool] { lock.withLock { finishedWrites } }

    func release() {
        lock.withLock { isReleased = true }
    }

    func dropLeaves(_ count: Int) {
        lock.withLock { leavesToDrop = count }
    }

    func setPresence(_: GameKind, isPresent: Bool) async throws {
        lock.withLock { startedWrites.append(isPresent) }
        let drops = lock.withLock {
            guard !isPresent, leavesToDrop > 0 else { return false }
            leavesToDrop -= 1
            return true
        }
        if drops { throw Dropped() }
        while isPresent, !lock.withLock({ isReleased }) {
            try await Task.sleep(for: .milliseconds(2))
        }
        lock.withLock { finishedWrites.append(isPresent) }
    }

    // swiftlint:disable async_without_await
    func setSettings(playStyle _: GamePlayStyle, language _: GameLanguage) async throws -> RemoteGameSettings {
        throw Unused()
    }

    func markSettingsSeen() async throws -> RemoteGameSettings {
        throw Unused()
    }

    func loadOverview() async throws -> RemoteGamesOverview {
        throw Unused()
    }

    func sendInvite(_: GameKind) async throws -> RemoteInviteResult {
        throw Unused()
    }

    func hideWaitingGame(_: GameKind) async throws {
        throw Unused()
    }
    // swiftlint:enable async_without_await
}

/// The loops every game screen shares.
@MainActor
struct GameScreenLoopsTests {
    private let gateway = HeldPresenceGateway()
    private let front = PresenceFront()

    /// The hour between heartbeats is real, so a test sees one heartbeat per beginning. The waits
    /// before a leaving write tries again take a moment.
    private func makeLoops() -> GameScreenLoops {
        GameScreenLoops(
            kind: .mindMeld,
            gateway: gateway,
            heartbeatInterval: .seconds(3_600),
            sleep: { try await Task.sleep(for: $0 < .seconds(60) ? .milliseconds(1) : $0) },
            front: front
        )
    }

    @Test func theLeavingWriteWaitsForAHeartbeatThatIsStillOnItsWay() async {
        let loops = makeLoops()
        loops.beginHeartbeat()
        #expect(await waitUntil { gateway.started == [true] })

        loops.endHeartbeat()
        // The leaving write would have gone out by now if it did not wait.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(gateway.started == [true])

        gateway.release()
        #expect(await waitUntil { gateway.finished == [true, false] })
    }

    @Test func leavingAndComingBackWritesInThatOrder() async {
        let loops = makeLoops()
        gateway.release()
        loops.beginHeartbeat()
        #expect(await waitUntil { gateway.finished == [true] })

        loops.endHeartbeat()
        loops.beginHeartbeat()

        #expect(await waitUntil { gateway.finished == [true, false, true] })
        loops.endHeartbeat()
    }

    @Test func aGameUnderTheCallSaysItIsClosedUntilTheCallGetsSmall() async {
        front.update(.at(.game(.mindMeld)))
        let loops = makeLoops()
        gateway.release()
        loops.beginHeartbeat()
        #expect(await waitUntil { gateway.finished == [true] })

        front.update(.at(.call))
        #expect(await waitUntil { gateway.finished == [true, false] })
        front.update(.at(.game(.mindMeld)))
        #expect(await waitUntil { gateway.finished == [true, false, true] })
        loops.endHeartbeat()
    }

    @Test func aDroppedLeavingWriteTriesAgain() async {
        let loops = makeLoops()
        gateway.release()
        gateway.dropLeaves(1)
        loops.beginHeartbeat()
        #expect(await waitUntil { gateway.finished == [true] })

        loops.endHeartbeat()

        #expect(await waitUntil { gateway.finished == [true, false] })
        #expect(gateway.started == [true, false, false])
    }

    @Test func aDroppedLeavingWriteGivesWayToComingBack() async {
        let loops = makeLoops()
        gateway.release()
        gateway.dropLeaves(5)
        loops.beginHeartbeat()
        #expect(await waitUntil { gateway.finished == [true] })

        loops.endHeartbeat()
        loops.beginHeartbeat()

        #expect(await waitUntil { gateway.finished == [true, true] })
        #expect(gateway.started == [true, false, true])
        loops.cancelHeartbeat()
    }
}
