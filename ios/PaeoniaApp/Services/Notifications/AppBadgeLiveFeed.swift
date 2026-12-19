import Foundation
import UserNotifications

/// Keeps the app icon number and the tab badges current while the app is open.
/// One subscription to `badges:get_badges` carries what waits for this person:
/// unread chats, answers to open, games that wait on them, and unseen stories.
/// Each new value goes to `AppBadges` and the icon. When the icon number changes
/// after the first one, the feed calls `badges:sync_badge`, so this person's
/// other phones get the number too. Pushes carry the number while the app is
/// closed (`backend/convex/lib/badges.ts`).
nonisolated struct AppBadgeLiveFeed: LiveFeed {
    var setIconBadge: @Sendable (Int) async -> Void = AppBadgeLiveFeed.setBadge
    /// The pause before subscribing again after a subscription finished on its own (`LiveResubscription`).
    var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }

    func run(session: SyncSession, live: LiveQueryService) async {
        guard session.activeCoupleID != nil else {
            // Nothing can wait without a couple.
            await Self.clear()
            return
        }

        var lastIcon: Int?
        var pacing = LiveResubscription(live: live, sleep: sleep)
        while !Task.isCancelled {
            pacing.opening()
            let followed = await follow(live: live, previousIcon: lastIcon)
            lastIcon = followed.icon
            guard await pacing.shouldSubscribeAgain(after: followed.end) else { return }
        }
    }

    private enum Event: Sendable {
        case result(LiveResult<ServerBadges>)
        /// The counts can have changed with the clock since the last value.
        case clockPassed
    }

    /// Follows one subscription until the server says its counts can change with the clock, such
    /// as a story leaving the Us tab, or until it finishes. A query reruns only when a row it read
    /// changes, so a new subscription with a new key is what counts again then.
    private func follow(
        live: LiveQueryService, previousIcon: Int?
    ) async -> (icon: Int?, end: LiveResubscription.End) {
        var lastIcon = previousIcon
        var receivedValue = false
        let results = live.subscribe(
            "badges:get_badges", args: ["p_refresh_key": UUID().uuidString], as: ServerBadges.self
        )
        let (events, continuation) = AsyncStream.makeStream(of: Event.self)
        let forwarding = Task {
            for await result in results {
                continuation.yield(.result(result))
            }
            continuation.finish()
        }
        var clock: Task<Void, Never>?
        defer {
            forwarding.cancel()
            clock?.cancel()
        }
        for await event in events {
            guard !Task.isCancelled else { break }
            guard case let .result(result) = event else { return (lastIcon, .renew) }
            switch result {
            case .failure:
                continue
            case let .value(badges):
                receivedValue = true
                // Each value counts from the server's clock when it ran, so it replaces the last wait.
                clock?.cancel()
                clock = badges.nextChange.map { wait in
                    Task {
                        guard (try? await Task.sleep(for: wait)) != nil else { return }
                        continuation.yield(.clockPassed)
                    }
                }
                lastIcon = await show(badges.counts, previousIcon: lastIcon)
            }
        }
        return (lastIcon, .finished(receivedValue: receivedValue))
    }

    /// Puts `counts` on the tabs and the icon, and returns the icon number. A changed number after
    /// the first goes to this person's other phones too.
    private func show(_ counts: AppBadgeCounts, previousIcon: Int?) async -> Int {
        await AppBadges.shared.update(counts)
        let icon = max(0, counts.icon)
        guard icon != previousIcon else { return icon }
        await setIconBadge(icon)
        if previousIcon != nil {
            try? await PaeoniaConvexClientProvider.shared.client().mutation("badges:sync_badge")
        }
        return icon
    }

    /// Nothing waits: zero on the icon and on every tab.
    static func clear() async {
        await AppBadges.shared.update(.zero)
        await setBadge(0)
    }

    static func setBadge(_ count: Int) async {
        try? await UNUserNotificationCenter.current().setBadgeCount(count)
    }
}

/// One result of `badges:get_badges`: the counts, and how long until the clock alone can change
/// them. Nil when only a write can.
private nonisolated struct ServerBadges: Decodable, Sendable {
    let counts: AppBadgeCounts
    let nextChange: Duration?

    private enum CodingKeys: String, CodingKey {
        case nextChangeInMs = "next_change_in_ms"
    }

    init(from decoder: any Decoder) throws {
        counts = try AppBadgeCounts(from: decoder)
        nextChange = try decoder.container(keyedBy: CodingKeys.self)
            .decodeIfPresent(Double.self, forKey: .nextChangeInMs)
            .map { .milliseconds($0) }
    }
}
