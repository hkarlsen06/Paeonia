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
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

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

            if dynamicTypeSize.isAccessibilitySize {
                Spacer(minLength: 0)
            } else {
                ZStack { sentLabel }
                    .frame(maxWidth: .infinity)
                // Let the middle stretch without squeezing the badge or Skip.
                if showsPartnerBadge { partnerBadge.layoutPriority(1) }
                if canSkip { skipButton.layoutPriority(1) }
            }
        }
        .contentMargins(for: .container, edges: .horizontal)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isSkipping)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: showsPartnerBadge)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: canSkip)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: question?.partnerHasDraft)
    }

    /// At larger sizes the skip label can take three full lines. Keep Close
    /// pinned and let the other actions scroll with the prompt.
    @ViewBuilder var scrollingActions: some View {
        sentLabel
        if showsPartnerBadge { partnerBadge }
        if canSkip { skipButton.frame(maxWidth: .infinity, alignment: .trailing) }
    }

    @ViewBuilder private var sentLabel: some View {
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

    @ViewBuilder
    private var skipButton: some View {
        if skipTitle == nil, question?.partnerHasDraft == true {
            Text(.dailyChallengeShuffleBlockedMessage(participants.partnerName))
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                .fixedSize(horizontal: false, vertical: true)
        } else {
            Button(action: onSkip) {
                Text(skipTitle ?? .dailyChallengeShuffleForBoth)
            }
            .buttonStyle(PaeoniaQuietButtonStyle(isLoading: isSkipping))
            .disabled(isSkipDisabled || isSkipping)
            .accessibilityIdentifier("daily.flow.skip")
        }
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
