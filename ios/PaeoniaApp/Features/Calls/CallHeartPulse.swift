import SwiftUI

/// What a developer scenario holds still on the call screen, so a screenshot shows it.
nonisolated struct CallScreenPins: Equatable, Sendable {
    /// The heart over the partner at its fullest.
    var heartHeld = false
    /// The Together sheet open.
    var togetherShown = false
    /// The sleep screen's buttons, which otherwise hide 4 seconds after a tap.
    var sleepControlsShown = false
}

extension EnvironmentValues {
    @Entry var callScreenPins = CallScreenPins()
}

/// A heart that pulses once over the partner's face or video each time `count` goes up, for a heart
/// either person sent. Under Reduce Motion it fades in and out without growing. It takes no touches.
struct CallHeartPulse: View {
    let count: Int
    var size: CGFloat = 96

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.callScreenPins.heartHeld) private var isHeld

    private struct Frame {
        var scale: CGFloat = 1
        var opacity: Double = 0
    }

    var body: some View {
        Group {
            if isHeld {
                heart
            } else {
                pulsing
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var heart: some View {
        Image(systemName: "heart.fill")
            .font(.system(size: size))
            .foregroundStyle(.paeoniaAccentPrimary)
            .shadow(color: .black.opacity(0.25), radius: 12, y: 4)
    }

    private var pulsing: some View {
        heart
            .keyframeAnimator(initialValue: Frame(), trigger: count) { heart, frame in
                heart.scaleEffect(frame.scale).opacity(frame.opacity)
            } keyframes: { _ in
                // Under Reduce Motion it stays at its size.
                KeyframeTrack(\.scale) {
                    MoveKeyframe(reduceMotion ? 1 : 0.6)
                    SpringKeyframe(reduceMotion ? 1 : 1.15, duration: 0.25, spring: .snappy)
                    SpringKeyframe(1, duration: 0.2)
                }
                KeyframeTrack(\.opacity) {
                    MoveKeyframe(0)
                    LinearKeyframe(1, duration: 0.12)
                    LinearKeyframe(1, duration: 0.45)
                    CubicKeyframe(0, duration: 0.35)
                }
            }
    }
}
