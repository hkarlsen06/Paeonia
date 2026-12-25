import CoreGraphics
import Foundation

/// The explicit beats of the celebration, used both to gate what is on screen and
/// to keep the particle field in step with the haptics and reveals.
enum PairingCelebrationPhase: Int, Comparable {
    case heartAppearing
    case absorbing
    case exploding
    case linking
    case settled

    static func < (lhs: PairingCelebrationPhase, rhs: PairingCelebrationPhase) -> Bool {
        lhs.rawValue < rhs.rawValue
    }
}

enum PairingCelebrationTiming {
    static let centerYRatio: CGFloat = 0.46
    static let heartSize: CGFloat = 72

    static let heartAppear: Double = 0.55
    static let absorb: Double = 2.4
    static let explode: Double = 0.9
    static let partnerHold: Double = 1.1
    static let landingSettle: Double = 0.8
    static let profilePhotoRevealGrace: Double = 0.35
}

struct PairingCelebrationSchedule {
    /// One soft haptic pulse in the build-up, followed by a pause of `gap` seconds.
    struct Pulse {
        var intensity: CGFloat
        var gap: Double
    }

    /// Rising intensity with shrinking gaps, so the moment before the burst feels
    /// like pressure building.
    static let pulses: [Pulse] = [
        Pulse(intensity: 0.16, gap: 0.45),
        Pulse(intensity: 0.22, gap: 0.40),
        Pulse(intensity: 0.28, gap: 0.38),
        Pulse(intensity: 0.35, gap: 0.33),
        Pulse(intensity: 0.43, gap: 0.29),
        Pulse(intensity: 0.52, gap: 0.23),
        Pulse(intensity: 0.62, gap: 0.18),
        Pulse(intensity: 0.72, gap: 0.14)
    ]
}

struct PairingCelebrationHaptics {
    var prepare: @MainActor () -> Void = {}
    var buildUp: @MainActor (CGFloat) -> Void
    var burst: @MainActor () -> Void
    var linked: @MainActor () -> Void
    /// Fired when the intro is skipped over by Reduce Motion for a fresh link.
    var settledWithoutIntro: @MainActor () -> Void

    static let live = PairingCelebrationHaptics(
        prepare: { PaeoniaHaptics.preparePairingLink() },
        buildUp: { PaeoniaHaptics.pairingLinkBuildUp(intensity: $0) },
        burst: {
            PaeoniaHaptics.pairingLinkExplosion()
        },
        linked: { PaeoniaHaptics.streakContinued() },
        settledWithoutIntro: {
            PaeoniaHaptics.pairedSuccessfully()
        }
    )
}
