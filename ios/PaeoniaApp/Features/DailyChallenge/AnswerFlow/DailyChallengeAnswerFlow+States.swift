import SwiftUI

extension DailyChallengeAnswerFlow {
    var phaseContent: some View {
        Group {
            if phase == .unavailable {
                unavailableState
            } else {
                answeringState
            }
        }
        // A question that arrives after the flow gave up on it fades in as well.
        .animation(PaeoniaMotion.stateChange, value: phase == .unavailable)
    }

    private var answerHeader: DailyAnswerFlowHeader {
        DailyAnswerFlowHeader(
            question: currentQuestion,
            participants: viewModel.participants,
            onClose: headerClose,
            canSkip: canSkipCurrent,
            isSkipDisabled: isSkipBlockedForCurrent || isSubmittingCurrent,
            isSkipping: isShufflingCurrent,
            onSkip: { Task { await skipCurrent() } }
        )
    }

    private var answeringState: some View {
        VStack(spacing: 0) {
            // Close and Skip can both be missing, as while the first day's question loads.
            // The row keeps its height, so the question doesn't move when Skip arrives.
            answerHeader
                .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                .partnerOverlayRegion(.avoid)

            ZStack {
                if let question = shownQuestion {
                    // The two questions overlap while one leaves and the next arrives.
                    ZStack {
                        answerStep(for: question)
                            .id(question.id)
                            .allowsHitTesting(committedAnswerHold == nil)
                            .transition(questionSwap)
                    }
                    .transition(.dailyAnswerStepReveal(reduceMotion: reduceMotion))
                } else {
                    DailyAnswerStepSkeleton()
                        .transition(.dailyAnswerStepReveal(reduceMotion: reduceMotion))
                }
            }
        }
        .padding(.top, PaeoniaSpacing.space8)
        // A skipped question drifts up and away as the new one rises into its place.
        .animation(reduceMotion ? nil : PaeoniaMotion.meaningfulMoment, value: shownQuestion?.id)
    }

    private func answerStep(for question: DailyChallengeQuestion) -> some View {
        DailyChallengeAnswerStep(
            question: question,
            viewModel: viewModel,
            header: answerHeader,
            isFocused: $isComposerFocused,
            visualHold: committedAnswerHold,
            isSubmitting: isSubmittingCurrent || committedAnswerHold != nil,
            isSubmitDisabled: isPrimaryDisabled,
            onSubmit: { Task { await submitCurrent() } }
        )
    }

    private var headerClose: (() -> Void)? {
        guard canClose else {
            return nil
        }
        return dismiss
    }

    private var shownQuestion: DailyChallengeQuestion? {
        heldQuestion ?? currentQuestion
    }

    /// The old question clears quickly, so the two prompts barely overlap.
    private var questionSwap: AnyTransition {
        guard !reduceMotion else { return .opacity }
        return .asymmetric(
            insertion: .opacity.combined(with: .offset(y: PaeoniaSpacing.space12))
                .animation(PaeoniaMotion.meaningfulMoment.delay(PaeoniaMotion.motionFast / 2)),
            removal: .opacity.combined(with: .offset(y: -PaeoniaSpacing.space12))
                .animation(PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionFast))
        )
    }

    private var unavailableState: some View {
        VStack(spacing: PaeoniaSpacing.space24) {
            Spacer()
            PaeoniaEmptyStateView(
                title: .dailyChallengeHomeNoChallengeTitle,
                message: .dailyChallengeHomeNoChallengeMessage,
                systemImage: "sparkles"
            )
            Spacer()
            Button {
                Task { await viewModel.startToday() }
            } label: {
                Text(.dailyChallengeStartButton)
            }
            .buttonStyle(PaeoniaPrimaryButtonStyle())

            Button(action: dismiss) {
                Text(.dailyChallengeFlowClose)
            }
            .buttonStyle(PaeoniaQuietButtonStyle())
        }
        .padding(.vertical, PaeoniaSpacing.space20)
        .contentMargins(for: .container, edges: .horizontal)
    }
}
