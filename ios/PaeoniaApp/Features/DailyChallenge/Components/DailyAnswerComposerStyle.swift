import SwiftUI

struct DailyAnswerComposerColors {
    let foreground: Color
    let secondary: Color
    let control: Color
    let accent: Color
    let selected: Color

    static let standard = Self(
        foreground: .paeoniaTextPrimary,
        secondary: .paeoniaTextSecondary,
        control: .paeoniaSurfaceSecondary,
        accent: .paeoniaAccentPrimary,
        selected: .paeoniaSurfaceHighlight
    )

    static let composer = Self(
        foreground: .paeoniaTextPrimary,
        secondary: .paeoniaTextSecondary,
        control: Color.paeoniaBackgroundSecondary.paeoniaShade(.strong),
        accent: .paeoniaAccentPrimary,
        selected: Color.paeoniaAccentWell
    )
}

extension EnvironmentValues {
    @Entry var dailyAnswerComposerColors = DailyAnswerComposerColors.standard
}

extension AnyTransition {
    /// For the parts of the answer composer that fold away while the keyboard is up. A
    /// removed view stays where it was while the composer moves, so they fade out fast
    /// and fade back in only once the content moving with the keyboard has passed them.
    static let dailyComposerFold = AnyTransition.asymmetric(
        insertion: .opacity.animation(PaeoniaMotion.stateChange.delay(PaeoniaMotion.motionFast)),
        removal: .opacity.animation(PaeoniaMotion.buttonPress)
    )
}

struct DailyAnswerFlowHeader: View {
    let question: DailyChallengeQuestion?
    let participants: DailyChallengeParticipants
    /// Nil hides Close, for a question that must be answered before the flow closes.
    let onClose: (() -> Void)?
    var canSkip = false
    var skipTitle: LocalizedStringResource?
    var isSkipDisabled = false
    var isSkipping = false
    var onSkip: () -> Void = {}
    /// A quiet line between Close and Skip, such as that the last answer was sent.
    var sentNote: LocalizedStringResource?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var showsPartnerBadge: Bool {
        question?.hasPartnerAnswer == true
    }

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if let onClose {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .semibold))
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: 40))
                .accessibilityLabel(Text(.dailyChallengeFlowClose))
                .accessibilityIdentifier("daily.flow.close")
            }

            ZStack {
                if let sentNote {
                    Label {
                        Text(sentNote)
                    } icon: {
                        Image(systemName: "checkmark").accessibilityHidden(true)
                    }
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .transition(.opacity)
                    .accessibilityIdentifier("daily.flow.sentNote")
                }
            }
            .frame(maxWidth: .infinity)

            // The middle stretches to fill whatever is left, so it must not take
            // width the badge and Skip need to stay on one line.
            if showsPartnerBadge {
                partnerBadge.layoutPriority(1)
            }

            if canSkip {
                skipButton.layoutPriority(1)
            }
        }
        .contentMargins(for: .container, edges: .horizontal)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isSkipping)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: showsPartnerBadge)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: canSkip)
    }

    private var skipButton: some View {
        Group {
            if let skipTitle {
                Button(action: onSkip) { Text(skipTitle) }
                    .buttonStyle(PaeoniaQuietButtonStyle(isLoading: isSkipping))
            } else {
                Button(action: onSkip) {
                    Image(systemName: "shuffle")
                        .font(.system(size: 17, weight: .semibold))
                        .modifier(PaeoniaButtonLoadingModifier(
                            isLoading: isSkipping, spinnerColor: .paeoniaTextPrimary
                        ))
                }
                .buttonStyle(PaeoniaGlassCircleButtonStyle(face: 40))
            }
        }
        .disabled(isSkipDisabled || isSkipping)
        .accessibilityLabel(Text(.dailyChallengeSkipButton))
        .accessibilityIdentifier("daily.flow.skip")
    }

    /// One line beside Skip. A name too long for the line leaves the avatar on its own.
    private var partnerBadge: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) {
                Text(.dailyChallengeRowNewPartnerAnswer(participants.partnerName))
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(1)
                partnerAvatar
            }
            partnerAvatar
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(.dailyChallengePartnerHidden(participants.partnerName)))
    }

    private var partnerAvatar: some View {
        PaeoniaCoupleAvatar(
            mediaAssetID: participants.partnerProfilePhotoAssetID,
            name: participants.partnerName,
            tint: .paeoniaAccentPrimary,
            size: 32,
            isCurrentUser: false
        )
    }
}

struct DailyAnswerComposerSendButton: View {
    let title: LocalizedStringResource
    let isBusy: Bool
    let isDisabled: Bool
    let onSend: () -> Void

    private var showsEnabled: Bool { !isDisabled || isBusy }

    var body: some View {
        Button(action: onSend) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: "arrow.up")
            }
            .font(PaeoniaTypography.button)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.center)
            .modifier(PaeoniaButtonLoadingModifier(isLoading: isBusy, spinnerColor: .paeoniaTextInverse))
            .padding(.horizontal, PaeoniaSpacing.space16)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .foregroundStyle(showsEnabled ? .paeoniaTextInverse : .paeoniaTextTertiary)
            .background(showsEnabled ? .paeoniaAccentPrimary : .paeoniaSurfaceDisabled, in: Capsule())
        }
        .buttonStyle(.paeoniaPressableCard)
        .disabled(isDisabled || isBusy)
        .accessibilityIdentifier("daily.flow.primary")
    }
}
