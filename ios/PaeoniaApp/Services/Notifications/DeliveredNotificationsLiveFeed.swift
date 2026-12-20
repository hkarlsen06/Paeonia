import ActivityKit
@preconcurrency import ConvexMobile
import Foundation
import UserNotifications

nonisolated struct DeliveredNotificationReference: Equatable, Hashable, Sendable {
    let identifier: String
    let notificationID: String?
    let expiresAt: Date?
    let turnGame: GameLiveActivityAttributes.Game?

    init(identifier: String, userInfo: [AnyHashable: Any]) {
        self.identifier = identifier
        notificationID = (userInfo["notification_id"] as? String)
            .flatMap(UUID.init(uuidString:))?.uuidString.lowercased()
        expiresAt = (userInfo["notification_expires_at"] as? String).flatMap(PaeoniaConvexClient.parseISO8601)
        if userInfo["type"] as? String == "game_turn_ready", let kind = userInfo["game_kind"] as? String {
            turnGame = GameLiveActivityAttributes.Game(rawValue: kind)
        } else {
            turnGame = nil
        }
    }

    init(_ notification: UNNotification) {
        self.init(identifier: notification.request.identifier, userInfo: notification.request.content.userInfo)
    }
}

nonisolated protocol DeliveredNotificationCenter: Sendable {
    func notifications() async -> [DeliveredNotificationReference]
    func remove(identifiers: [String]) async
}

nonisolated struct SystemDeliveredNotificationCenter: DeliveredNotificationCenter {
    func notifications() async -> [DeliveredNotificationReference] {
        await UNUserNotificationCenter.current().deliveredNotifications().map(DeliveredNotificationReference.init)
    }

    func remove(identifiers: [String]) {
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: identifiers)
    }
}

/// Follows the server state of alerts still in Notification Center, including reads on another phone.
/// Rescans each minute for alerts delivered while suspended and for deadlines that pass while offline.
nonisolated struct DeliveredNotificationsLiveFeed: LiveFeed {
    var center: any DeliveredNotificationCenter = SystemDeliveredNotificationCenter()
    var now: @Sendable () -> Date = { Date() }
    var sleep: @Sendable () async throws -> Void = { try await Task.sleep(for: .seconds(60)) }

    func run(session: SyncSession, live: LiveQueryService) async {
        while !Task.isCancelled {
            let instant = now()
            let references = await center.notifications()
            await DeliveredNotifications.removeExpiredOrCovered(references, at: instant, from: center)
            guard !Task.isCancelled else { return }
            await withTaskGroup(of: Void.self) { group in
                let ids = Array(Set(references.compactMap(\.notificationID)))
                for start in stride(from: 0, to: ids.count, by: 100) {
                    let batch = Array(ids[start..<min(start + 100, ids.count)])
                    group.addTask {
                        let results = live.subscribe(
                            "notificationState:get_obsolete_notifications",
                            args: [
                                "p_notification_ids": batch.map { $0 as ConvexEncodable? },
                                "p_now": PaeoniaConvexClient.formatISO8601(instant)
                            ],
                            as: [String].self
                        )
                        for await result in results {
                            guard !Task.isCancelled else { return }
                            guard case let .value(obsolete) = result else { continue }
                            let obsoleteIDs = Set(obsolete)
                            await DeliveredNotifications.remove(
                                references.filter { $0.notificationID.map(obsoleteIDs.contains) ?? false }, from: center
                            )
                        }
                    }
                }
                try? await sleep()
                group.cancelAll()
            }
        }
    }
}

nonisolated extension DeliveredNotifications {
    /// A turn alert can arrive before iOS gives the app the Live Activity's update token.
    /// Keep the fallback until this phone actually shows "Your turn" for that game.
    private static func shownTurn(
        state: ActivityState, content: ActivityContent<GameLiveActivityAttributes.ContentState>, at now: Date
    ) -> GameLiveActivityAttributes.Game? {
        guard state == .active, content.state.phase == .playing, content.state.turn == .yours,
              content.staleDate.map({ $0 > now }) ?? true else { return nil }
        return content.state.gameKind
    }

    @concurrent
    static func removeExpiredOrCovered(
        _ references: [DeliveredNotificationReference], at now: Date, from center: any DeliveredNotificationCenter
    ) async {
        let turns = references.contains { $0.turnGame != nil }
            ? Set(Activity<GameLiveActivityAttributes>.activities.compactMap {
                shownTurn(state: $0.activityState, content: $0.content, at: now)
            }) : []
        await remove(references.filter { reference in
            if let expiry = reference.expiresAt, expiry <= now { return true }
            return reference.turnGame.map(turns.contains) ?? false
        }, from: center)
    }

    @concurrent
    static func clearTurnIfShown(
        state: ActivityState, content: ActivityContent<GameLiveActivityAttributes.ContentState>,
        at now: Date = Date(),
        from center: any DeliveredNotificationCenter = SystemDeliveredNotificationCenter()
    ) async {
        guard let game = shownTurn(state: state, content: content, at: now) else { return }
        let alerts = await center.notifications()
        await remove(alerts.filter { $0.turnGame == game }, from: center)
    }

    @concurrent
    static func remove(
        _ references: [DeliveredNotificationReference], from center: any DeliveredNotificationCenter
    ) async {
        guard !references.isEmpty else { return }
        // A new alert may have replaced one under the same collapse identifier during the server check.
        let current = await center.notifications()
        let wanted = Set(references)
        let identifiers = current.filter(wanted.contains).map(\.identifier)
        guard !Task.isCancelled, !identifiers.isEmpty else { return }
        await center.remove(identifiers: identifiers)
    }

    /// A foreground activation may precede the next feed rescan.
    @concurrent
    static func reconcile() async {
        let center = SystemDeliveredNotificationCenter()
        let instant = Date()
        let references = await center.notifications()
        await removeExpiredOrCovered(references, at: instant, from: center)
        let ids = Array(Set(references.compactMap(\.notificationID)))
        struct Arguments: Encodable {
            let notificationIDs: [String]
            let now: Date

            enum CodingKeys: String, CodingKey {
                case notificationIDs = "p_notification_ids"
                case now = "p_now"
            }
        }
        for start in stride(from: 0, to: ids.count, by: 100) {
            guard !Task.isCancelled else { return }
            let batch = Array(ids[start..<min(start + 100, ids.count)])
            guard let obsolete: [String] = try? await PaeoniaConvexClientProvider.shared.client().query(
                "notificationState:get_obsolete_notifications",
                args: Arguments(notificationIDs: batch, now: instant)
            ) else { continue }
            let obsoleteIDs = Set(obsolete)
            await DeliveredNotifications.remove(
                references.filter { $0.notificationID.map(obsoleteIDs.contains) ?? false }, from: center
            )
        }
    }
}
