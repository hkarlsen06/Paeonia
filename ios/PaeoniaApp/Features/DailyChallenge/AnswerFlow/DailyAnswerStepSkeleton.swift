import SwiftUI

/// `DailyChallengeAnswerStep` while today's question is still being read or made: the
/// same layout, with grey lines where the question goes and an empty answer card.
struct DailyAnswerStepSkeleton: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title) private var questionSize: CGFloat = 32
    @State private var isDimmed = false

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                // As in the step, the card sits under the question and both scroll.
                ScrollView {
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                        question
                        composer
                    }
                }
                .scrollBounceBehavior(.basedOnSize)
            } else {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space16) {
                    question
                        .frame(maxHeight: .infinity, alignment: .top)
                    composer
                }
            }
        }
        .contentMargins(for: .container, edges: .horizontal)
        .padding(.top, PaeoniaSpacing.space16)
        .padding(.bottom, PaeoniaSpacing.space12)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.commonLoading))
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(PaeoniaMotion.standardCurve(duration: 1.2).repeatForever()) { isDimmed = true }
        }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            Text(.homeDailyPromptEyebrow)
                .paeoniaEyebrowStyle()
            // Never shown as text: the redaction draws its lines at the prompt's size.
            Text(verbatim: "Today's question is on its way to you both")
                .font(.system(size: questionSize, weight: .medium, design: .serif))
                .fixedSize(horizontal: false, vertical: true)
                .redacted(reason: .placeholder)
                .opacity(isDimmed ? 0.5 : 1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var composer: some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            VStack(alignment: .trailing, spacing: PaeoniaSpacing.space12) {
                Text(verbatim: " ")
                    .font(PaeoniaTypography.body)
                    .lineLimit(2, reservesSpace: true)
                    .frame(maxWidth: .infinity)
                DailyAnswerComposerSendButton(
                    title: .dailyChallengeSubmitButton,
                    isBusy: false,
                    isDisabled: true,
                    onSend: {}
                )
            }
            .padding(PaeoniaSpacing.space16)
            .background(.paeoniaSurfacePrimary, in: shape)
            .overlay {
                shape.strokeBorder(.paeoniaAccentPrimary.opacity(0.14), lineWidth: PaeoniaRadius.strokeHairline)
            }

            Text(.dailyChallengeComposerSharingNote)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .frame(maxWidth: .infinity)
        }
    }
}

extension AnyTransition {
    /// The answer step taking over from its skeleton. The question comes into focus from a
    /// soft blur, with the timing of `paeoniaLoadingReveal`. Nothing moves or scales, and
    /// the skeleton fades a moment behind the step, so the eyebrow and the answer card,
    /// drawn the same in both, barely dim.
    static func dailyAnswerStepReveal(reduceMotion: Bool) -> AnyTransition {
        let insertion = reduceMotion ? AnyTransition.opacity : AnyTransition(FocusIn())
        let removal = PaeoniaMotion.standardCurve(duration: PaeoniaMotion.motionDefault)
            .delay(PaeoniaMotion.motionFast / 2)
        return .asymmetric(
            insertion: insertion.animation(PaeoniaMotion.loadingReveal),
            removal: .opacity.animation(removal)
        )
    }
}

private struct FocusIn: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .blur(radius: phase.isIdentity ? 0 : 10)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

#if DEBUG
#Preview {
    DailyAnswerStepSkeleton()
        .background { PaeoniaGlowBackground() }
        .preferredColorScheme(.dark)
}
#endif
