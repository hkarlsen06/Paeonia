import Foundation
import Observation

/// Spreads out what an opening app asks the server for. ConvexMobile sends every open subscription
/// again when its socket reconnects, so an app that came back asked for everything in one burst of
/// about 20 queries, on a server that runs 16 at a time.
///
/// Subscriptions no open screen needs at once wait here (`waitingPaths`). They close when the app
/// goes to the background and open a second after it is active with a connected socket. A tab's own
/// subscriptions never wait while that tab is on screen. Screens show the phone's saved copy until
/// the result comes.
@Observable
final class LiveOpening {
    private enum Stage {
        case background
        /// Active, but the socket is not connected or nothing waits yet.
        case connecting
        /// Active and connected. The first subscriptions are running.
        case settling
        case settled
    }

    /// Each path that waits, and the tab that shows its data, if one does.
    private static let waitingPaths: [String: LiveFeedTopic?] = [
        "boardGames:get_board_game_marks": .gamesTab,
        "callPlans:get_call_plans": nil,
        "favorites:list_favorites": nil,
        "games:get_games_overview": .gamesTab,
        "letters:get_letters": nil,
        "memories:get_memories": .memoriesTab,
        "notificationState:get_obsolete_notifications": nil,
        "topics:get_topics_overview": .questionsTab,
    ]

    private var stage = Stage.background
    @ObservationIgnored private var isConnected = false
    @ObservationIgnored private var hasWaiters = false
    @ObservationIgnored private var settling: Task<Void, Never>?
    @ObservationIgnored private let demand: LiveFeedDemand
    @ObservationIgnored private let settle: @Sendable () async throws -> Void

    init(
        demand: LiveFeedDemand,
        settle: @escaping @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(1)) }
    ) {
        self.demand = demand
        self.settle = settle
    }

    static func waits(_ path: String) -> Bool {
        waitingPaths[path] != nil
    }

    /// Whether a subscription to `path` may be open now. Observable.
    func allows(_ path: String) -> Bool {
        guard let tab = Self.waitingPaths[path], stage != .settled else { return true }
        return tab.map(demand.visibleTabTopics.contains) ?? false
    }

    /// A subscription starts to wait. A launch connects the socket before it unlocks the keys and
    /// starts its subscriptions, so the second counts from the last one that arrives.
    func startWaiting() {
        hasWaiters = true
        restartSettling()
        settleIfConnected()
    }

    func becameActive() {
        // Control Center and alerts make the app inactive without sending it to the background.
        guard stage == .background else { return }
        stage = .connecting
        settleIfConnected()
    }

    func enteredBackground() {
        settling?.cancel()
        stage = .background
    }

    /// A socket that died while the app was suspended still reads as connected for a moment, so a
    /// drop while settling starts the second again.
    func connectionChanged(isConnected: Bool) {
        self.isConnected = isConnected
        if isConnected {
            settleIfConnected()
        } else {
            restartSettling()
        }
    }

    private func restartSettling() {
        guard stage == .settling else { return }
        settling?.cancel()
        stage = .connecting
    }

    private func settleIfConnected() {
        guard stage == .connecting, isConnected, hasWaiters else { return }
        stage = .settling
        settling = Task { [settle] in
            guard (try? await settle()) != nil, !Task.isCancelled else { return }
            stage = .settled
        }
    }
}
