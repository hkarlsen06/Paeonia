import Foundation
import SwiftUI

/// Runs the reveal of a finished story and owns every value the screen draws
/// from it. The screen calls `begin` once. The steps then play on a schedule, or
/// the settled state shows at once (Reduce Motion, or a tap).
///
/// What the screen does with each value:
/// - `scrolledToTop`: fade the bottom out and scroll the page to the top.
/// - `titleProgress`: pass it to `StoryChainTitleText`. `titleShown` says the
///   title has started.
/// - `bylineShown`, `statsShown`, `actionsShown`: fade those rows up.
/// - `bloomStart`: pass it to `StoryChainTitleText`, so the petals burst from the title.
/// - `ornamentShown`: pass it to `StoryChainOrnament`.
///
/// `GameRevealRun` plays the steps, so no step or haptic can happen after the
/// timeline settled or stopped.
@Observable
final class StoryChainRevealTimeline {
    // MARK: State the screen draws

    /// The page scrolls to the top and the bottom fades out.
    private(set) var scrolledToTop = false
    private(set) var titleShown = false
    /// How much of the title has written itself in, from 0 to 1. It changes inside
    /// a linear animation, so `StoryChainTitleText` follows it frame by frame.
    private(set) var titleProgress: Double = 0
    private(set) var bylineShown = false
    private(set) var ornamentShown = false
    /// When the petals burst, or nil before the burst and when the reveal settled
    /// without playing.
    private(set) var bloomStart: Date?
    private(set) var statsShown = false
    /// The star and the button.
    private(set) var actionsShown = false
    private(set) var isSettled = false
    /// The settled state was shown without playing, so nothing should animate.
    private(set) var wasSkipped = false
    /// The story being revealed. The bloom uses it as its seed.
    private(set) var storyID: UUID?

    @ObservationIgnored private let run = GameRevealRun()

    var hasBegun: Bool { storyID != nil }

    /// True while a tap can still end the reveal early.
    var canSkip: Bool { hasBegun && !isSettled }

    // MARK: Entry points

    /// Starts the reveal. Later calls do nothing.
    func begin(storyID: UUID, reduceMotion: Bool) {
        guard self.storyID == nil else { return }
        self.storyID = storyID
        if reduceMotion {
            applySettledState()
            playAnswerRevealed()
            return
        }
        run.start(
            StoryChainRevealScript.steps(schedule: .standard),
            apply: { [weak self] in self?.apply($0) },
            finish: { [weak self] in self?.isSettled = true }
        )
    }

    /// Jumps to the settled state without repeating haptics.
    func skip() {
        guard canSkip else { return }
        run.cancel()
        withAnimation(PaeoniaMotion.stateChange) {
            applySettledState()
        }
    }

    /// Ends the run when the view goes away.
    func stop() {
        guard canSkip else { return }
        run.cancel()
        applySettledState()
    }

    // MARK: Script

    private func apply(_ event: StoryChainRevealEvent) {
        switch event {
        case .scrollTop:
            withAnimation(PaeoniaMotion.meaningfulMoment) {
                scrolledToTop = true
            }
        case .title:
            PaeoniaHaptics.selection()
            GameSound.page.play()
            titleShown = true
            withAnimation(.linear(duration: StoryChainRevealSchedule.standard.titleDuration)) {
                titleProgress = 1
            }
        case .bloom:
            bloomStart = Date()
            playAnswerRevealed()
        case .byline:
            withAnimation(PaeoniaMotion.meaningfulMoment) {
                bylineShown = true
            }
        case .ornament:
            withAnimation(PaeoniaMotion.celebrationReveal) {
                ornamentShown = true
            }
        case .stats:
            withAnimation(PaeoniaMotion.meaningfulMoment) {
                statsShown = true
            }
        case .actions:
            withAnimation(PaeoniaMotion.cardReveal) {
                actionsShown = true
            }
        }
    }

    private func playAnswerRevealed() {
        PaeoniaHaptics.answerRevealed()
        GameSound.chime.play()
    }

    private func applySettledState() {
        scrolledToTop = true
        titleShown = true
        titleProgress = 1
        bylineShown = true
        ornamentShown = true
        bloomStart = nil
        statsShown = true
        actionsShown = true
        wasSkipped = true
        isSettled = true
    }
}
