import Foundation
import QuartzCore
import SwiftUI

/// Runs the scripted pairing celebration and owns every value the view renders
/// from it.
///
/// The view calls `begin` once. The timeline then plays the intro, waits briefly
/// for the partner's name first, or settles at once (no intro, or Reduce Motion).
/// A skip settles the intro. Leaving before the reveal keeps it available.
/// Every run has an id, and each step
/// checks it after sleeping, so no step, haptic, or completion call can happen
/// after the timeline has settled.
@Observable
final class PairingCelebrationTimeline {
    /// Whether the celebration is still deciding, waiting for the partner's name,
    /// playing its intro, or showing the final state directly. Starting
    /// undecided avoids a one-frame flash of the settled layout before `begin`.
    enum Mode {
        case undecided
        case waitingForPartner
        case playing
        case settled
    }

    /// How large the partner's avatar is while it bursts out of the heart.
    static let heroScale: CGFloat = 1.45

    private(set) var mode: Mode = .undecided
    private(set) var phase: PairingCelebrationPhase = .heartAppearing
    private(set) var particlePlayback = PairingCelebrationParticlePlayback(started: CACurrentMediaTime())

    private(set) var partnerRevealed = false
    private(set) var partnerOpacity: Double = 0
    private(set) var partnerScale: CGFloat = 0.5
    private(set) var partnerLanded = false
    private(set) var partnerGlow: CGFloat = 24

    private(set) var surroundingsShown = false
    private(set) var dismissButtonShown = false

    @ObservationIgnored private let sound = PairingCelebrationSoundPlayer()
    @ObservationIgnored private let schedule: PairingCelebrationSchedule
    @ObservationIgnored private let haptics: PairingCelebrationHaptics
    @ObservationIgnored private let isPartnerPhotoLoading: @MainActor () -> Bool
    @ObservationIgnored private var onIntroComplete: (() -> Void)?
    @ObservationIgnored private var hasBegun = false
    @ObservationIgnored private var hasCompleted = false
    @ObservationIgnored private var runID = 0
    @ObservationIgnored private var introTask: Task<Void, Never>?
    @ObservationIgnored private var hapticsTask: Task<Void, Never>?

    /// Nil uses the real schedule and haptics. Default arguments are evaluated
    /// off the main actor, so the main-actor defaults are resolved in here.
    init(
        schedule: PairingCelebrationSchedule? = nil,
        haptics: PairingCelebrationHaptics? = nil,
        continuingHeart: Bool = false,
        isPartnerPhotoLoading: @escaping @MainActor () -> Bool = { false }
    ) {
        self.schedule = schedule ?? .standard
        self.haptics = haptics ?? .live
        self.isPartnerPhotoLoading = isPartnerPhotoLoading
        particlePlayback.heartIsVisibleAtStart = continuingHeart
    }

    var isSettled: Bool {
        phase == .settled
    }

    /// True while a tap or the VoiceOver action can still end the intro.
    var canSkip: Bool {
        mode == .waitingForPartner || (mode == .playing && phase != .settled)
    }

    /// The heart is on screen from the wait until the burst.
    var showsHeart: Bool {
        if mode == .undecided { return particlePlayback.heartIsVisibleAtStart }
        return (mode == .waitingForPartner || mode == .playing) && phase <= .exploding
    }

    var showsParticles: Bool {
        mode == .playing && phase <= .exploding
    }

    // MARK: - Entry points

    /// Starts the celebration once per uninterrupted appearance.
    ///
    /// Count the intro at the reveal or an intentional skip. An encryption
    /// check may cover the screen before the partner's name has even arrived.
    func begin(
        playsIntro: Bool,
        reduceMotion: Bool,
        partnerNameKnown: Bool,
        onIntroComplete: @escaping () -> Void
    ) {
        guard !hasBegun else { return }
        hasBegun = true
        self.onIntroComplete = onIntroComplete

        // No intro: the app launched straight into the paired space, or Reduce
        // Motion is on. Nothing waits and nothing moves. A real, fresh link still
        // gets a light success haptic.
        guard playsIntro, !reduceMotion else {
            applySettledState()
            if playsIntro {
                sound.prepare()
                haptics.settledWithoutIntro()
                sound.release()
            }
            complete()
            return
        }

        if partnerNameKnown {
            play()
        } else {
            waitForPartnerName()
        }
    }

    /// The partner's name is known now. Starts the intro if it was waiting.
    func partnerNameDidArrive() {
        guard mode == .waitingForPartner else { return }
        play()
    }

    /// Jumps to the final state. Ignored when the intro is not running.
    func skip() {
        finishEarly(animated: true)
    }

    func finishWithoutMotion() {
        finishEarly(animated: false)
    }

    /// A gate can remove the view and then restore it with either the same
    /// timeline or a new one. Neither case should skip an unseen reveal.
    func stop() {
        guard !hasCompleted else {
            sound.stop()
            finishWithoutMotion()
            return
        }
        cancelWork()
        onIntroComplete = nil
        hasBegun = false
        phase = .heartAppearing
        mode = .undecided
    }

    // MARK: - Sequence

    private func finishEarly(animated: Bool) {
        guard canSkip else {
            return
        }

        cancelWork()
        if animated {
            withAnimation(PaeoniaMotion.stateChange) {
                applySettledState()
            }
        } else {
            applySettledState()
        }
        complete()
    }

    /// Shows the heart alone while the partner's name loads.
    private func waitForPartnerName() {
        mode = .waitingForPartner

        let id = beginRun()
        introTask = Task { [weak self] in
            guard let self, await pause(schedule.partnerNameWait, id) else {
                return
            }
            play()
        }
    }

    private func play() {
        let heartIsVisible = mode == .waitingForPartner || particlePlayback.heartIsVisibleAtStart
        let id = beginRun()
        // Cancellation discards audio buffers. Queue preparation after it so the
        // intro keeps its prepared audio. Warm the haptics before the visual clock.
        sound.prepare()
        haptics.prepare()
        mode = .playing
        particlePlayback = PairingCelebrationParticlePlayback(
            started: CACurrentMediaTime(), heartIsVisibleAtStart: heartIsVisible
        )

        introTask = Task { [weak self] in
            await self?.runIntro(id)
        }
    }

    private func runIntro(_ id: Int) async {
        // A task cancelled before it first runs still starts, so check up front.
        guard isCurrent(id) else { return }
        guard await pause(schedule.heartAppear, id) else { return }

        await waitForPartnerPhoto(id)
        guard isCurrent(id), await absorbParticles(id) else { return }

        revealPartner()
        guard await pause(schedule.partnerHold, id) else { return }

        linkPartner()
        guard await pause(schedule.landingSettle, id) else { return }

        finish()
    }

    /// 2 + 3. Particles are pulled inward while haptic pressure accumulates.
    /// Returns `false` if the sequence ended before the climax.
    private func absorbParticles(_ id: Int) async -> Bool {
        phase = .absorbing
        let absorption = PairingCelebrationParticlePlayback.Absorption(
            since: CACurrentMediaTime(), duration: schedule.absorb,
            releaseDuration: min(PairingCelebrationTiming.explode, schedule.partnerHold)
        )
        particlePlayback.stage = .absorbing(absorption)
        sound.absorb(releasingAt: absorption.impact)

        hapticsTask = Task { [weak self] in
            await self?.buildHapticPressure(id)
        }
        let reachedClimax = await pause(max(0, absorption.impact - CACurrentMediaTime()), id)
        guard isCurrent(id) else { return false }
        hapticsTask?.cancel()
        hapticsTask = nil
        return reachedClimax
    }

    /// 4. The core bursts outward and reveals the partner's avatar at the center.
    private func revealPartner() {
        complete()
        phase = .exploding
        haptics.burst()

        partnerRevealed = true
        withAnimation(.spring(response: 0.5, dampingFraction: 0.62)) {
            partnerScale = Self.heroScale
            partnerOpacity = 1
        }
    }

    /// 5. The partner glides into place and the rest of the linked state settles in.
    private func linkPartner() {
        phase = .linking
        haptics.linked()
        withAnimation(.spring(response: 0.82, dampingFraction: 0.84)) {
            partnerScale = 1
            partnerLanded = true
            partnerGlow = 7
        }
        withAnimation(.spring(response: 0.6, dampingFraction: 0.86).delay(0.16)) {
            surroundingsShown = true
        }
    }

    /// 6. The intro is done and the button becomes available.
    private func finish() {
        phase = .settled
        withAnimation(.spring(response: 0.5, dampingFraction: 0.86)) {
            dismissButtonShown = true
        }
    }

    /// The final state, shown at once by Reduce Motion, a launch without an intro,
    /// a skip, or `stop`.
    private func applySettledState() {
        mode = .settled
        phase = .settled
        partnerRevealed = false
        surroundingsShown = true
        dismissButtonShown = true
    }

    /// Fires `onIntroComplete` the first time and never again.
    private func complete() {
        guard !hasCompleted else {
            return
        }
        hasCompleted = true

        let callback = onIntroComplete
        onIntroComplete = nil
        callback?()
    }

    // MARK: - Timing helpers

    private func beginRun() -> Int {
        cancelWork()
        return runID
    }

    /// Cancels running tasks and invalidates their id, so a task that is already
    /// past its cancellation check still stops at its next step.
    private func cancelWork() {
        sound.stop()
        runID += 1
        introTask?.cancel()
        introTask = nil
        hapticsTask?.cancel()
        hapticsTask = nil
    }

    private func isCurrent(_ id: Int) -> Bool {
        id == runID && !Task.isCancelled
    }

    /// Sleeps for `seconds`, returning `false` if this run was cancelled or replaced.
    private func pause(_ seconds: Double, _ id: Int) async -> Bool {
        try? await Task.sleep(for: .seconds(seconds))
        return isCurrent(id)
    }

    private func buildHapticPressure(_ id: Int) async {
        for pulse in schedule.pulses {
            guard isCurrent(id) else {
                return
            }

            haptics.buildUp(pulse.intensity)
            try? await Task.sleep(for: .seconds(pulse.gap))
        }
    }

    /// Gives the partner's photo a short moment to finish loading so the avatar
    /// does not flip from initials to a photo during the burst.
    private func waitForPartnerPhoto(_ id: Int) async {
        let deadline = CACurrentMediaTime() + schedule.partnerPhotoGrace
        while isPartnerPhotoLoading(), CACurrentMediaTime() < deadline, isCurrent(id) {
            try? await Task.sleep(for: .milliseconds(40))
        }
    }
}
