import Foundation

/// Whose turn runs when both partners start the same thing and only one may run: a screen share, or
/// both cameras. The newest start takes over, as in FaceTime. Arrival order cannot say which start is
/// newest, because two starts inside the relay's delay each arrive after the other phone's own. So
/// each start takes a turn one higher than any turn this call has used on either phone, and the phone
/// with the lower turn stops. Equal turns mean both started before either heard the other, and then
/// the caller's start stays. A call keeps one `CallTurns` for shares and another for both cameras.
nonisolated struct CallTurns: Equatable, Sendable {
    /// The turn of what this phone runs, nil while it runs nothing.
    private(set) var own: Int?
    /// The turn of what the partner runs, nil while they run nothing.
    private(set) var partners: Int?
    /// The highest turn either phone has used in this call.
    private var latest = 0

    mutating func startOwn() {
        latest += 1
        own = latest
    }

    mutating func stopOwn() {
        own = nil
    }

    /// Starts or stops this phone's turn to match whether it runs now. True when that changed it, so
    /// the partner is told.
    mutating func ownRuns(_ isRunning: Bool) -> Bool {
        guard isRunning != (own != nil) else { return false }
        if isRunning { startOwn() } else { stopOwn() }
        return true
    }

    mutating func partnerChanged(to turn: Int?) {
        partners = turn
        latest = max(latest, turn ?? 0)
    }

    /// Hears the partner's turn. True when the partner runs and this phone's wish to run, whether it
    /// runs now or waits for a block to lift, yields to theirs. A wish that waits holds no turn, so the
    /// partner's newer start cancels it, and the end of the block can't take over again without the
    /// person asking.
    mutating func partnerTakesOver(_ turn: Int?, isCaller: Bool, canRun: Bool) -> Bool {
        partnerChanged(to: turn)
        return partners != nil && (own == nil || ownGivesWay(isCaller: isCaller))
    }

    /// True when both run and the partner's should run instead of this phone's.
    func ownGivesWay(isCaller: Bool) -> Bool {
        guard let own, let partners else { return false }
        return partners > own || (partners == own && !isCaller)
    }
}
