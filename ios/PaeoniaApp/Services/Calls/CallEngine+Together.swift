import UIKit

/// Together during a call: hearts, from "Send a heart", and what each
/// person opens to do together. Both go over the call's relay and never reach the server, so call
/// hearts do not count toward the Us tab's hearts. `docs/features/calling.md` has the decisions.
extension CallEngine {
    @discardableResult func sendHeart() -> Bool {
        guard let run, !run.isFinished, isUnderWay, run.sentHearts.allows(at: .now) else { return false }
        run.media?.sendHeart()
        center?.session?.heartPulses += 1
        // The person feels the same heartbeat the partner's phone plays.
        CallHaptics.heart()
        return true
    }

    func watchHearts(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerHeart = { [weak self, weak run] in
            guard let self, let run, run === self.run, !run.isFinished, run.playedHearts.allows(at: .now)
            else { return }
            center?.session?.heartPulses += 1
            // In sleep mode a heart makes no sound and no taps, and VoiceOver stays quiet too,
            // because this person may be asleep. The phone decides now, whatever the mode was
            // when the partner sent it.
            guard center?.session?.sleep.isAsleepHere != true else { return }
            center?.session?.partnerHearts += 1
            // Haptics cannot play in the background, so a locked phone or another app hears a
            // quiet heartbeat in the call's own audio instead.
            if UIApplication.shared.applicationState == .active {
                CallHaptics.heart()
            } else {
                GameSound.heartbeat.play(in: .app)
            }
        }
    }

    /// Today's question, the drawing and Games come only from a tap in Together, so each tap tells the
    /// partner again. A topic, a memory or a round is told as it opens, once, and never back to the
    /// partner who opened it. A round carries a turn, so a move both phones make at once ends on one question.
    func shareTogether(_ together: CallTogether) {
        let isTap = switch together {
        case .question, .drawing, .games: true
        case .topic, .round, .memory: false
        }
        guard let run, !run.isFinished, isUnderWay,
              isTap || (together != run.sentTogether && together != run.receivedTogether)
        else { return }
        run.sentTogether = together
        let turn: Int? = if case .round = together { run.roundTurns.next() } else { nil }
        run.media?.sendTogether(together, turn: turn)
    }

    func watchTogether(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerTogether = { [weak self, weak run] together, turn in
            guard let self, let run, run === self.run, !run.isFinished else { return }
            if let turn, !run.roundTurns.follows(turn, isCaller: run.machine.isCaller) { return }
            run.receivedTogether = together
            center?.session?.partnerTogether = CallTogetherNews(id: UUID(), together: together)
        }
    }

    private var isUnderWay: Bool {
        center?.session?.phase.isUnderWay == true
    }
}

/// Numbers the moves of the live round on both phones. Without it, two phones that move to different
/// questions at once would each follow the other's and end swapped.
nonisolated struct CallRoundTurns: Equatable, Sendable {
    /// The highest turn either phone has used in this call.
    private var latest = 0
    /// The turn of this phone's last move, nil before it moved.
    private var own: Int?

    mutating func next() -> Int {
        latest += 1
        own = latest
        return latest
    }

    /// Whether this phone follows the partner's move with `turn`. A move made before the partner heard
    /// this phone's last one loses to it, and two made at once go to the caller's.
    mutating func follows(_ turn: Int, isCaller: Bool) -> Bool {
        defer { latest = max(latest, turn) }
        guard let own, turn <= own else { return true }
        return turn == own && !isCaller
    }
}

/// Lets through at most 3 hearts in any second, so a burst of taps neither floods the relay nor
/// buzzes the partner's phone without a pause.
nonisolated struct CallHeartRate {
    static let limit = 3
    static let window: Duration = .seconds(1)

    private var recent: [ContinuousClock.Instant] = []

    mutating func allows(at now: ContinuousClock.Instant) -> Bool {
        recent.removeAll { now - $0 >= Self.window }
        guard recent.count < Self.limit else { return false }
        recent.append(now)
        return true
    }
}
