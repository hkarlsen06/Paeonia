import Foundation
import Testing
@testable import PaeoniaApp

struct AppBadgeLiveFeedTests {
    private struct Badges: Encodable {
        var questions = 1
        var games = 0
        var us = 0
        var more = 0
        var icon = 1
        var nextChangeInMs: Double?

        enum CodingKeys: String, CodingKey {
            case questions, games, us, more, icon
            case nextChangeInMs = "next_change_in_ms"
        }
    }

    @Test func asksAgainOnlyWhenTheServerSaysTheClockCanChangeTheCounts() async throws {
        let transport = RecordingLiveTransport()
        let iconWrites = LockedBox<[Int]>([])
        let feed = AppBadgeLiveFeed(setIconBadge: { count in iconWrites.mutate { $0.append(count) } })
        let task = Task {
            await feed.run(
                session: SyncSession(userID: UUID(), activeCoupleID: UUID()),
                live: LiveQueryService(transport: transport)
            )
        }
        defer { task.cancel() }

        try #require(await waitUntil { transport.subscriptionCount == 1 })
        try transport.send(Badges(nextChangeInMs: 50))
        try #require(await waitUntil { transport.subscriptionCount == 2 })
        let keys = transport.args.value.compactMap { $0["p_refresh_key"] }
        #expect(Set(keys).count == 2)

        // A newer value replaces the wait, here with none.
        try transport.send(Badges(nextChangeInMs: 50))
        try transport.send(Badges(nextChangeInMs: nil))
        try await Task.sleep(for: .milliseconds(300))
        #expect(transport.subscriptionCount == 2)
        #expect(iconWrites.value == [1])
    }

    /// After a partner deleted their account, the server refused every subscription and the feed
    /// asked again every 20 to 50 ms. Right after pairing it also refuses until both phones have the
    /// couple's keys, so the feed waits and asks again rather than stopping.
    @Test func aRefusalWaitsBeforeAskingAgain() async throws {
        let transport = RecordingLiveTransport()
        let waits = LockedBox<[Duration]>([])
        let feed = AppBadgeLiveFeed(setIconBadge: { _ in }, sleep: { delay in
            waits.mutate { $0.append(delay) }
        })
        let task = Task {
            await feed.run(
                session: SyncSession(userID: UUID(), activeCoupleID: UUID()),
                live: LiveQueryService(transport: transport)
            )
        }
        defer { task.cancel() }

        try #require(await waitUntil { transport.subscriptionCount == 1 })
        transport.fail(PaeoniaConvexError.server(code: PaeoniaConvexError.accessDeniedCode, message: "refused"))

        #expect(await waitUntil { transport.subscriptionCount == 2 })
        #expect(waits.value == [.seconds(1)])
    }

    /// Reading offline, a subscription finishes as it opens, so the feed waits before each new one.
    @Test func aSubscriptionThatFinishesAtOnceWaitsBeforeTheNext() async throws {
        let keys = LiveFeedKeys()
        keys.alice.installOffline(keys.pair.session(for: keys.pair.alice))
        let waits = LockedBox<[Duration]>([])
        let feed = AppBadgeLiveFeed(setIconBadge: { _ in }, sleep: { delay in
            waits.mutate { $0.append(delay) }
            if waits.value.count >= 2 { try await Task.sleep(for: .seconds(3_600)) }
        })
        let task = Task {
            await feed.run(
                session: SyncSession(userID: UUID(), activeCoupleID: UUID()),
                live: LiveQueryService(transport: RecordingLiveTransport(), encryption: keys.alice)
            )
        }
        defer { task.cancel() }

        #expect(await waitUntil { waits.value.count == 2 })
        #expect(waits.value.allSatisfy { $0 > .zero })
    }
}
