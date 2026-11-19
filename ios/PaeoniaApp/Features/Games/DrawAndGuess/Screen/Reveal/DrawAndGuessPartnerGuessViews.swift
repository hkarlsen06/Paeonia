import SwiftUI

/// The square on the drawer's result screen. While the partner replays the
/// drawing, it plays where their replay is. Otherwise it shows the whole drawing.
struct DrawAndGuessDrawerSquareContent: View {
    let viewModel: DrawAndGuessViewModel
    let partnerGuess: DrawAndGuessPartnerGuess?
    let side: CGFloat

    private var followsReplay: Bool { partnerGuess?.replayClock != nil }

    var body: some View {
        ZStack {
            if followsReplay {
                GameReplaySurface(frames: viewModel.partnerReplayFrames, side: side)
                    .allowsHitTesting(false)
                    .transition(.opacity)
            } else {
                DrawAndGuessRevealDrawing(viewModel: viewModel, side: side)
                    .transition(.opacity)
            }
        }
        // Only opacity changes, so this also suits Reduce Motion.
        .animation(PaeoniaMotion.stateChange, value: followsReplay)
    }
}

/// The tiles under the drawer's square on the result screen while the round is
/// open, with a line that says whose letters they are.
struct DrawAndGuessDrawerSlots: View {
    let word: String
    let guess: DrawAndGuessPartnerGuess?
    let partnerName: String

    private var label: LocalizedStringResource {
        guess == nil ? .gamesDrawAndGuessResultYourWord : .gamesDrawAndGuessResultGuessing(partnerName)
    }

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(label)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
            DrawAndGuessPartnerSlots(word: word, guess: guess)
        }
        .accessibilityIdentifier("draw.result.partnerSlots")
    }
}

/// Read-only slots in the drawer's word's layout. While `guess` is set they show
/// the partner's letters in the same place, so nothing moves when the partner
/// starts or stops. Without a guess they spell the word, or stay empty when
/// `spellsWord` is false because the screen shows the word elsewhere.
struct DrawAndGuessPartnerSlots: View {
    let word: String
    let guess: DrawAndGuessPartnerGuess?
    var size: DrawAndGuessTileSize = .regular
    var spellsWord = true

    /// Never begins, so the slots never light up as on the reveal.
    @State private var timeline = DrawAndGuessRevealTimeline()
    @Namespace private var namespace

    private var idleSlots: DrawAndGuessSlots {
        let empty = DrawAndGuessSlots(answer: word)
        guard spellsWord else { return empty }
        return DrawAndGuessSlots(answer: word, letters: empty.answer.map(Optional.some))
    }

    var body: some View {
        // The word and the partner's letters cross-fade on top of each other.
        ZStack {
            DrawAndGuessAnswerSlots(
                slots: guess?.slots ?? idleSlots,
                timeline: timeline,
                namespace: namespace,
                isRevealed: false,
                litsGreen: false,
                wrongGuessCount: guess?.wrongCount ?? 0,
                isShowingWrongGuess: guess?.isWrong ?? false,
                size: size
            )
            // A new view when the partner starts or stops, so their shake count
            // going back to 0 does not shake the word.
            .id(guess == nil)
            .transition(.opacity)
        }
        // Only opacity changes, so this also suits Reduce Motion.
        .animation(PaeoniaMotion.stateChange, value: guess == nil)
    }
}
