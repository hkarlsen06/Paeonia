import SwiftUI

/// The centered column beside the drawing needs the result's full height as
/// the tiles leave. Otherwise every beat moves the answer and Continue again.
/// In a single column, each row still joins the scroll at its own beat.
private struct RevealSlot<Content: View>: View {
    let shown: Bool
    let timeline: DrawAndGuessRevealTimeline
    @ViewBuilder var content: Content

    @Environment(\.isGameSideColumn) private var sideColumn

    var body: some View {
        if shown {
            content
        } else if sideColumn && timeline.gridCollapsed && !timeline.actionsShown {
            content.hidden().accessibilityHidden(true)
        }
    }
}

struct DrawAndGuessRevealRows: View {
    let viewModel: DrawAndGuessViewModel
    let timeline: DrawAndGuessRevealTimeline
    let reveal: DrawAndGuessReveal
    let title: LocalizedStringResource
    var isFocused: AccessibilityFocusState<Bool>.Binding
    let isDrawer: Bool

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let transition = reduceMotion ? AnyTransition.opacity : .paeoniaRise
        VStack(spacing: PaeoniaSpacing.space16) {
            RevealSlot(shown: timeline.titleShown, timeline: timeline) {
                DrawAndGuessRevealTitle(
                    title: title, isFocused: isFocused, solveMs: reveal.solveMs,
                    earnedSpeedBonus: viewModel.revealEarnedSpeedBonus,
                    animates: timeline.titleShown && !timeline.wasSkipped && !reduceMotion
                )
                .transition(transition)
            }
            if let score = viewModel.revealScore, timeline.panelShown || score.largestGain > 0 {
                RevealSlot(shown: timeline.panelShown, timeline: timeline) {
                    DrawAndGuessScorePanel(
                        score: score,
                        me: viewModel.me,
                        partner: viewModel.partner,
                        isCounting: timeline.scoreCounting,
                        countProgress: timeline.scoreProgress,
                        animates: !timeline.wasSkipped && !reduceMotion,
                        isHeldOffline: viewModel.sendState == .heldOnPhone
                    )
                    .transition(transition)
                }
            }
            // The guesser's result has to reach the server before it can take a reaction.
            if isDrawer || reveal.isConfirmed {
                RevealSlot(shown: timeline.actionsShown, timeline: timeline) {
                    DrawAndGuessReactionRow(viewModel: viewModel)
                        .transition(isDrawer && !reduceMotion
                            ? .opacity.combined(with: .scale(scale: 0.9)) : transition)
                }
            }
        }
    }
}

struct DrawAndGuessContinueButton: View {
    let viewModel: DrawAndGuessViewModel
    let timeline: DrawAndGuessRevealTimeline
    let title: LocalizedStringResource
    var showsWaitingLine = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RevealSlot(shown: timeline.buttonShown, timeline: timeline) {
            if showsWaitingLine {
                Text(.gamesDrawAndGuessWaitChoosing(viewModel.partnerName))
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .transition(.opacity)
                    .accessibilityIdentifier("draw.reveal.partnerChoosing")
            }
            Button {
                PaeoniaHaptics.gameContinued()
                Task { await viewModel.continueFromReveal() }
            } label: {
                GameContinueLabel(
                    title: title, partnerName: viewModel.partnerName, continuation: viewModel.continuation
                )
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())
            .transition(reduceMotion ? .opacity : .paeoniaRise)
            .accessibilityIdentifier("draw.reveal.continue")
        }
    }
}

/// The reveal's one headline, such as "Got it!".
private struct DrawAndGuessRevealTitle: View {
    let title: LocalizedStringResource
    var isFocused: AccessibilityFocusState<Bool>.Binding
    /// How long the guess took, shown under the headline. Nil shows nothing.
    let solveMs: Int?
    let earnedSpeedBonus: Bool
    let animates: Bool

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            Text(title)
                .font(PaeoniaTypography.collectionHeroTitle)
                .foregroundStyle(.paeoniaTextPrimary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
                .accessibilityAddTraits(.isHeader)
                .accessibilityFocused(isFocused)
                .accessibilityIdentifier("draw.reveal.title")
            if let solveMs {
                DrawAndGuessSolveTime(ms: solveMs, earnedSpeedBonus: earnedSpeedBonus, animates: animates)
            }
        }
    }
}
