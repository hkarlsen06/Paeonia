import Observation

/// Where the partner is, for every screen that says the partner is in it: a game's presence line, its
/// invite button and sounds, the game card on Us and in Games, and the drawing's "watching" line.
/// The app's presence room (`PartnerPresenceModel`) says within a second where the partner is, even
/// when their phone dies, so it decides whenever it knows. Otherwise the screen's own room or the
/// server's heartbeat decides. `MainTabView` keeps it current.
@MainActor @Observable
final class PartnerPlace {
    nonisolated enum Sighting: Equatable, Sendable {
        /// Either partner hides their presence, or this phone has not heard where the partner is.
        case unknown
        /// Out of the app.
        case away
        case at(AppPlace)

        init(_ partner: PartnerState?) {
            switch partner {
            case .away: self = .away
            case let .here(presence): self = presence.place.map(Sighting.at) ?? .unknown
            case .hidden, nil: self = .unknown
            }
        }

        /// In the game, or its chat over the board. `inGame` is what the game's own room and the
        /// server's heartbeat say.
        func isHere(in kind: GameKind, inGame: Bool) -> Bool {
            switch self {
            case .unknown: inGame
            case .away: false
            case let .at(place): place.game == kind
            }
        }

        /// `roomSays` is what the place's own room says. Out of the app does not overrule a room: a
        /// screen outside the tabs, such as the first day's drawing, runs no app presence, and a room
        /// hears the app leave by itself.
        func isAt(_ place: AppPlace, roomSays: Bool) -> Bool {
            switch self {
            case .unknown, .away: roomSays
            case let .at(partnerPlace): partnerPlace == place
            }
        }
    }

    static let shared = PartnerPlace()

    private(set) var sighting = Sighting.unknown

    /// Every open game and the game cards read their presence again when the partner's place changes.
    func update(_ partner: PartnerState?) {
        let next = Sighting(partner)
        guard next != sighting else { return }
        sighting = next
        LocalStoreChanges.post(.games, ownerUserID: nil)
    }

    func isHere(in kind: GameKind, inGame: Bool) -> Bool {
        sighting.isHere(in: kind, inGame: inGame)
    }

    func isAt(_ place: AppPlace, roomSays: Bool) -> Bool {
        sighting.isAt(place, roomSays: roomSays)
    }
}
