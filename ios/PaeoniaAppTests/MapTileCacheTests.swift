import Foundation
import Testing
@testable import PaeoniaApp

/// MapLibre answers a tile cache clear only in the foreground. The purge must not wait for it.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct MapTileCacheTests {
    private struct ClearFailed: Error {}

    @Test func pausedClearDoesNotHoldThePurge() async throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        let paused = PausedClears()
        let cache = MapTileCache(defaults: defaults, deadline: .milliseconds(50), protectedDataAvailable: { true }) {
            paused.add($0)
        }

        try await cache.clear()
        try await cache.clear()
        #expect(cache.isPending)

        // The earlier clear finishing must not drop the later one's marker.
        paused.finish(0)
        #expect(cache.isPending)
        paused.finish(1)
        #expect(!cache.isPending)
    }

    @Test func aFailedClearIsRepeatedUntilOneFinishes() async throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var clears = 0
        let failing = MapTileCache(defaults: defaults, protectedDataAvailable: { true }) {
            clears += 1
            $0(ClearFailed())
        }
        await #expect(throws: ClearFailed.self) { try await failing.clear() }
        #expect(failing.isPending)

        let relaunched = MapTileCache(defaults: defaults, protectedDataAvailable: { true }) {
            clears += 1
            $0(nil)
        }
        relaunched.finishPendingClear()
        relaunched.finishPendingClear()
        #expect(clears == 2)
        #expect(!relaunched.isPending)
    }

    @Test func aLockedDeviceKeepsTheClearForTheUnlock() async throws {
        let (defaults, suite) = try Self.defaults()
        defer { defaults.removePersistentDomain(forName: suite) }
        var unlocked = false
        var clears = 0
        let cache = MapTileCache(defaults: defaults, protectedDataAvailable: { unlocked }) {
            clears += 1
            $0(nil)
        }
        try await cache.clear()
        #expect(clears == 0)
        #expect(cache.isPending)

        unlocked = true
        cache.finishPendingClear()
        #expect(clears == 1)
        #expect(!cache.isPending)
    }

    private static func defaults() throws -> (UserDefaults, String) {
        let suite = "MapTileCacheTests.\(UUID().uuidString)"
        return (try #require(UserDefaults(suiteName: suite)), suite)
    }
}

@MainActor
private final class PausedClears {
    private var done: [@MainActor @Sendable ((any Error)?) -> Void] = []

    func add(_ completion: @escaping @MainActor @Sendable ((any Error)?) -> Void) {
        done.append(completion)
    }

    func finish(_ index: Int) {
        done[index](nil)
    }
}
