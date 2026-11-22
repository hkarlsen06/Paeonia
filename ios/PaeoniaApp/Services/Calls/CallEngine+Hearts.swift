import UIKit

/// Hearts during a call: a double-tap on the partner, or "Send a heart" in Together, sends one over
/// the call's relay. They do not count toward the Us tab's hearts. `docs/calling-plan.md` has the
/// decisions.
extension CallEngine {
    func sendHeart() {
        guard let run, !run.isFinished, isUnderWay, run.sentHearts.allows(at: .now) else { return }
        run.media?.sendHeart()
        center?.session?.heartPulses += 1
    }

    func watchHearts(of media: CallMediaSession, in run: CallRun) {
        media.onPartnerHeart = { [weak self, weak run] in
            guard let self, let run, run === self.run, !run.isFinished, run.playedHearts.allows(at: .now)
            else { return }
            center?.session?.heartPulses += 1
            center?.session?.partnerHearts += 1
            // Haptics cannot play in the background, so a locked phone or another app hears a
            // quiet heartbeat in the call's own audio instead.
            if UIApplication.shared.applicationState == .active {
                CallHaptics.heart()
            } else {
                GameSound.heartbeat.play()
            }
        }
    }

    private var isUnderWay: Bool {
        switch center?.session?.phase {
        case .active, .reconnecting: true
        default: false
        }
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
