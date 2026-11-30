import Observation

/// Where a screen that tells the partner it is open sits, so `PresenceFront` knows when it is in front.
nonisolated enum PresenceSpot: Equatable, Sendable {
    /// A screen whose place the partner's pill names: a game (with its chat over the board), the
    /// drawing, the Us tab.
    case place(AppPlace)
    /// A screen that is in front wherever this person is, unless the call covers the app: a chat,
    /// which tells the tabs it is on screen and so makes the place itself, and the first day's
    /// drawing over the tabs.
    case anyPlace
}

/// What this phone has in front. Every presence it sends follows it: a game's heartbeat, a relay room,
/// a chat's open room. A screen that claims a spot (`claim`) tells the partner it is there only while
/// that spot is in front, so nothing under the call's window or under another tab says this person is
/// somewhere the pill does not. `MainTabView` keeps it current from `PartnerPresenceModel.ownPlace`.
@MainActor @Observable
final class PresenceFront {
    nonisolated enum State: Equatable, Sendable {
        /// No tabs run, such as in the first day's sequence before them, or in a test. Every spot counts
        /// as in front, and each screen follows the app's own state.
        case unknown
        /// The app is in the background.
        case away
        /// The place the partner sees for this person.
        case at(AppPlace)

        func shows(_ spot: PresenceSpot) -> Bool {
            switch (self, spot) {
            case (.unknown, _): true
            case (.away, _): false
            case let (.at(front), .anyPlace): front != .call
            case let (.at(front), .place(.game(kind))): front.game == kind
            case let (.at(front), .place(place)): front == place
            }
        }
    }

    static let shared = PresenceFront()

    private(set) var state = State.unknown
    @ObservationIgnored private var claims: [ObjectIdentifier: WeakClaim] = [:]

    func update(_ state: State) {
        guard state != self.state else { return }
        self.state = state
        claims = claims.filter { $0.value.claim != nil }
        for box in claims.values {
            box.claim?.follow(state)
        }
    }

    /// Calls `onChange` now with whether `spot` is in front, and again each time that changes, until the
    /// claim is cancelled or released.
    func claim(_ spot: PresenceSpot, onChange: @escaping (Bool) -> Void) -> PresenceClaim {
        let claim = PresenceClaim(spot: spot, front: self, onChange: onChange)
        claims[ObjectIdentifier(claim)] = WeakClaim(claim: claim)
        claim.follow(state)
        return claim
    }

    fileprivate func release(_ claim: PresenceClaim) {
        claims[ObjectIdentifier(claim)] = nil
    }

    private struct WeakClaim {
        weak var claim: PresenceClaim?
    }
}

/// A screen's hold on its spot. Released, it stops hearing about the front.
@MainActor
final class PresenceClaim {
    let spot: PresenceSpot
    private weak var front: PresenceFront?
    private var onChange: ((Bool) -> Void)?
    private var isInFront: Bool?

    fileprivate init(spot: PresenceSpot, front: PresenceFront, onChange: @escaping (Bool) -> Void) {
        self.spot = spot
        self.front = front
        self.onChange = onChange
    }

    fileprivate func follow(_ state: PresenceFront.State) {
        let next = state.shows(spot)
        guard next != isInFront else { return }
        isInFront = next
        onChange?(next)
    }

    func cancel() {
        onChange = nil
        front?.release(self)
        front = nil
    }
}
