import Foundation
import SwiftUI

package enum PaeoniaMotion {
    package static let motionFast: TimeInterval = 0.16
    package static let motionDefault: TimeInterval = 0.24
    package static let motionSlow: TimeInterval = 0.36
    package static let motionMorph: TimeInterval = 0.5
    package static let motionCelebration: TimeInterval = 0.55
    package static let homeLayoutDuration = motionMorph
    package static let homeCameraDuration: TimeInterval = 0.9

    /// Paeonia's ease-out, `cubic-bezier(0.23, 1, 0.32, 1)`. It moves most of the way in the
    /// first third, so a press, a view coming in or going out, or a change of state answers
    /// at once and then settles. Use it for anything that enters, leaves or changes state.
    /// The built-in `.easeOut` starts too gently to feel instant.
    package static func easeOut(duration: TimeInterval) -> Animation {
        .timingCurve(0.23, 1, 0.32, 1, duration: duration)
    }

    /// Paeonia's ease-in-out, `cubic-bezier(0.65, 0, 0.35, 1)`, for something that travels
    /// on screen from one place to another, a morph, and a loop that breathes or drifts.
    /// Home's map camera moves along the same curve. Never use it for a press or for a view
    /// coming in, because its slow start delays the moment the person is watching.
    package static func standardCurve(duration: TimeInterval) -> Animation {
        .timingCurve(standardTiming, duration: duration)
    }

    /// `standardCurve` for keyframes.
    package static let standardTiming = UnitCurve.bezier(
        startControlPoint: UnitPoint(x: 0.65, y: 0), endControlPoint: UnitPoint(x: 0.35, y: 1)
    )

    package static let buttonPress = easeOut(duration: motionFast)
    /// The finger compresses a control quickly. The release can reverse mid-spring.
    package static let pressDown = easeOut(duration: 0.12)
    package static let pressRelease = Animation.spring(duration: motionDefault, bounce: 0.1)
    package static let banner = Animation.spring(duration: 0.32, bounce: 0.08)
    /// A panel that tracks a drag, such as a conversation or a story reply.
    package static let panelSlide = Animation.spring(duration: motionDefault, bounce: 0)
    package static let illustrationEntrance = Animation.spring(duration: motionSlow, bounce: 0.12)
    package static let entranceRise: CGFloat = 14

    package static func entrance(order: Int, reduceMotion: Bool) -> Animation {
        guard !reduceMotion else { return buttonPress }
        return Animation.spring(duration: motionSlow, bounce: 0.08)
            .delay(min(Double(order) * 0.05, motionFast))
    }

    package static let stateChange = easeOut(duration: motionDefault)

    /// When what `stateChange` moves is at rest, with a few frames to spare.
    package static let stateChangeSettled = Duration.seconds(motionDefault + 0.06)

    /// Follows the keyboard's own slide, for layout that changes as it opens or closes.
    /// Its notification says 0.38 s, but measured frame by frame on iOS 27 it moves
    /// like this spring.
    package static let keyboard = Animation.spring(duration: 0.25, bounce: 0)
    /// The chat composer opening or closing its reply bar, edit bar, or attachment drawer. Also
    /// the voice recording bar growing out of what starts it, in the composer and on the call's
    /// no-answer screen.
    package static let composerBar = Animation.spring(response: 0.26, dampingFraction: 0.86)
    /// Something squashed under a finger springing back past its shape when the finger lifts.
    package static let squishRelease = Animation.spring(duration: 0.3, bounce: 0.26)
    /// Something a finger dragged going back to rest, or on to where the drag sent it. A
    /// spring keeps the finger's speed when a new drag catches it halfway.
    package static let dragRelease = Animation.spring(duration: motionDefault, bounce: 0.15)
    /// The preview and its inset can travel the entire length of the screen after a throw.
    package static let callTileRelease = Animation.spring(duration: 0.35, bounce: 0.15)
    /// Cards and the map's visible height move together. A pan to a new city takes longer.
    package static let homeLayoutChange = standardCurve(duration: homeLayoutDuration)
    package static let cardReveal = Animation.spring(duration: motionDefault, bounce: 0.18)
    /// Once the flap passes vertical, the paper can slide in front of it.
    package static let envelopeFlap = Animation.spring(duration: motionMorph, bounce: 0.12)
    package static let flapClearance: TimeInterval = 0.22
    /// The flap closing over a letter. Slower than it opens, so the turn reads.
    package static let envelopeClose = Animation.spring(duration: 0.75, bounce: 0.1)
    /// A screen, step or game phase giving way to the next. Longer than `stateChange`
    /// because the whole screen changes.
    package static let meaningfulMoment = easeOut(duration: motionSlow)
    /// Text and numbers coming into focus once their data loads (`paeoniaLoadingReveal`).
    package static let loadingReveal = Animation.spring(duration: 0.28, bounce: 0)
    /// A count that changes in front of the person rolling its digits to the new value, such
    /// as a day count at midnight or a distance as the partner moves. Pair it with
    /// `.contentTransition(.numericText(value:))`.
    package static let countRoll = easeOut(duration: 0.6)
    package static let pairedScreenTransition = Animation.spring(duration: motionCelebration, bounce: 0.16)

    /// Blooms a celebratory reward surface — the daily-challenge streak screen — into
    /// place. A gentle, slightly-settling spring, slower than `cardReveal`, so the
    /// content arrives like a reward growing in rather than snapping. Paced to give
    /// the streak flame's own count-up room to take over once it lands.
    package static let celebrationReveal = Animation.spring(duration: motionCelebration, bounce: 0.18)

    /// Drives the hero morph that expands the daily prompt card into the full
    /// answering flow. A smooth spring with only a hint of settle, so the morphing
    /// eyebrow, progress bar, and button glide into their new positions and sizes
    /// without visibly overshooting — bouncier springs make morphing text wobble.
    ///
    /// The flow's content reveal is animated with this same curve so the surface
    /// uncovers in lockstep with the gliding elements rather than drifting out of
    /// sync with them.
    package static let heroMorph = Animation.spring(duration: motionMorph, bounce: 0.1)

    /// The call overlay's layers growing into each other, and the call bubble and the partner's
    /// avatar settling in a corner, so the avatar moves like the bubble it becomes.
    package static let callOverlay = Animation.spring(callOverlaySpring)
    static let callOverlayDuration: TimeInterval = 0.4
    private static let callOverlaySpring = Spring(duration: callOverlayDuration, bounce: 0.12)

    /// A phone's second camera sliding onto the call's stage or off it while the other pictures make
    /// room or take it back, all in one spring (`CallTileSlide`).
    package static let callSlide = Animation.spring(callSlideSpring)
    nonisolated private static let callSlideSpring = Spring(duration: 0.35, bounce: 0)

    /// From a slide's start until it has settled, which runs past the spring's duration.
    package static let callSlideDuration = Duration.seconds(callSlideSpring.settlingDuration)

    /// From a slide's start until its tiles are within 5% of their new shape, which the eye takes as
    /// laid out, well before the spring settles.
    nonisolated static let callSlideShaped = callSlideSpring.settlingDuration(target: 1.0, epsilon: 0.05)

    /// The streak sheet's stem growing out to the couple's day count, opening each
    /// flower it passes.
    package static let stemGrowth = standardCurve(duration: 0.9).delay(0.25)
}

extension AnyTransition {
    /// A small mark, such as a checkmark or a badge, popping in. It grows from 90% while it
    /// fades, because a mark that grows from nothing looks like it came from nowhere.
    package static let paeoniaPop = AnyTransition.scale(scale: 0.9).combined(with: .opacity)

    /// Only the arriving phase rises. The outgoing one keeps its place as it fades.
    package static let paeoniaRise = AnyTransition.opacity.combined(with: .offset(y: PaeoniaSpacing.space12))

    package static func paeoniaPhase(reduceMotion: Bool) -> AnyTransition {
        reduceMotion ? .opacity : .asymmetric(insertion: .paeoniaRise, removal: .opacity)
    }
}

extension View {
    /// A quiet pulse for a redacted line or recording light. Apply to the indicator only.
    package func paeoniaPulse(minimumOpacity: Double, duration: TimeInterval) -> some View {
        modifier(PaeoniaPulse(minimumOpacity: minimumOpacity, duration: duration))
    }
}

private struct PaeoniaPulse: ViewModifier {
    let minimumOpacity: Double
    let duration: TimeInterval

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        if reduceMotion || scenePhase != .active {
            content
        } else {
            content.phaseAnimator([false, true]) { indicator, dimmed in
                indicator.opacity(dimmed ? minimumOpacity : 1)
            } animation: { _ in
                PaeoniaMotion.standardCurve(duration: duration)
            }
        }
    }
}
