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
}
