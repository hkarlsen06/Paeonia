import Foundation

/// The hub's order rules.
extension GamesViewModel {
    /// The game the partner has open. The app's presence decides whenever it knows where the partner
    /// is, so a game they left under the call's screen or behind another tab does not count. Otherwise
    /// the server's heartbeats decide, in the server's order.
    nonisolated static func partnerGames(
        in overview: RemoteGamesOverview?,
        sighting: PartnerPlace.Sighting
    ) -> [GameKind] {
        switch sighting {
        case .unknown: (overview?.presence ?? []).filter(\.partnerPresent).map(\.kind)
        case .away: []
        case let .at(place): place.game.map { [$0] } ?? []
        }
    }

    /// When either partner last had each game open, for the games ever opened.
    nonisolated static func lastPlayed(in overview: RemoteGamesOverview?) -> [GameKind: Date] {
        var lastPlayed: [GameKind: Date] = [:]
        for entry in overview?.presence ?? [] {
            lastPlayed[entry.kind] = entry.lastPlayedAt
        }
        return lastPlayed
    }

    /// The games the partner is in, then the games waiting for this person, played
    /// most recently first.
    nonisolated static func featuredOrder(
        _ kinds: [GameKind],
        partnerGames: [GameKind],
        yourTurn: Set<GameKind>,
        lastPlayed: [GameKind: Date]
    ) -> [GameKind] {
        let catalog = GameKind.allCases.filter(kinds.contains)
        let rest = catalog.filter { !partnerGames.contains($0) }
        let waiting = recentFirst(rest.filter(yourTurn.contains), lastPlayed: lastPlayed)
        return partnerGames.filter(catalog.contains) + waiting
    }

    /// A fixed catalog rotation by couple day, shared by both phones. Opening a
    /// game must not change the pick before the next day.
    nonisolated static func todaysPick(
        _ kinds: [GameKind],
        today: LockScreenCalendarDate
    ) -> GameKind? {
        let catalog = GameKind.allCases.filter(kinds.contains)
        guard !catalog.isEmpty else { return nil }
        let day = today.dayNumber
        return catalog[((day % catalog.count) + catalog.count) % catalog.count]
    }

    /// The games played most recently first, then the games neither partner ever
    /// opened in catalog order.
    nonisolated static func recentFirst(_ kinds: [GameKind], lastPlayed: [GameKind: Date]) -> [GameKind] {
        let catalog = GameKind.allCases.filter(kinds.contains)
        let played = catalog.filter { lastPlayed[$0] != nil }
            .sorted { lastPlayed[$0, default: .distantPast] > lastPlayed[$1, default: .distantPast] }
        return played + catalog.filter { lastPlayed[$0] == nil }
    }
}
