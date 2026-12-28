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

/// The page's top row: Close, then what the partner has done with the question or the button for another
/// one, and the partner's avatar in the corner. Nothing in it wraps or shrinks. Without the room, the button
/// becomes an icon, and the line about the partner moves under the question.
struct DailyAnswerFlowHeader: View {
    let question: DailyChallengeQuestion?
    let participants: DailyChallengeParticipants
    /// Nil hides Close, for a question that must be answered before the flow closes.
    let onClose: (() -> Void)?
    var canSkip = false
    /// Nil is the daily question's, which gives both a new one.
    var skipTitle: LocalizedStringResource?
    var isSkipDisabled = false
    var isSkipping = false
    var onSkip: () -> Void = {}
    /// A quiet line beside Close, such as that the last answer was sent.
    var sentNote: LocalizedStringResource?
    /// The row has no room for the line about the partner, so `movedStatus` shows it under the question.
    @Binding var isStatusMoved: Bool

    @State private var isConfirmingSkip = false
    @Environment(\.callBubbleSource) private var overlay
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var hasPartnerAnswer: Bool { question?.hasPartnerAnswer == true }

    /// While the partner writes, the daily question can't change under them.
    private var isPartnerWriting: Bool {
        canSkip && skipTitle == nil && question?.partnerHasDraft == true
    }

    private var status: LocalizedStringResource? {
        if hasPartnerAnswer { return .dailyChallengeRowNewPartnerAnswer(participants.partnerName) }
        return isPartnerWriting ? .dailyChallengeShuffleBlockedMessage(participants.partnerName) : nil
    }

    private var avatarIsBeside: Bool { overlay?.toolbarAvatarEdge == .trailing }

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
                .givesWayToPresenceCard()
            }
            if overlay?.toolbarAvatarEdge == .leading { PresenceToolbarSlot() }
            ZStack {
                // At larger sizes the note scrolls with the question instead.
                if !dynamicTypeSize.isAccessibilitySize { sentLabel }
            }
            .givesWayToPresenceCard(as: .title)
            .frame(maxWidth: .infinity)
            // Let the middle stretch without squeezing what stands beside the avatar.
            if let status { statusInRow(status).layoutPriority(1).givesWayToPresenceCard() }
            if canSkip, !isPartnerWriting { skipButton.layoutPriority(1).givesWayToPresenceCard() }
            if avatarIsBeside { PresenceToolbarSlot() }
        }
        // Close, the avatar and the button can all be missing, as while the first day's question loads.
        // The row keeps its height, so the question doesn't move when one of them comes.
        .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
        .contentMargins(for: .container, edges: .horizontal)
        // An iPad window's own buttons sit in this corner, over Close.
        .containerCornerOffset(.leading, sizeToFit: true)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isSkipping)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: hasPartnerAnswer)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: canSkip)
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: isPartnerWriting)
        .alert(Text(.dailyChallengeShuffleConfirmTitle), isPresented: $isConfirmingSkip) {
            Button(role: .cancel) {} label: { Text(.commonCancel) }
            Button(action: onSkip) { Text(.dailyChallengeShuffleConfirmAction) }
        }
    }

    @ViewBuilder var sentLabel: some View {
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

    /// The line about the partner, under the question while it is too long for the row.
    @ViewBuilder var movedStatus: some View {
        if isStatusMoved, let status { statusText(status).transition(.opacity) }
    }

    // MARK: - The partner

    private func statusInRow(_ status: LocalizedStringResource) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: PaeoniaSpacing.space8) {
                statusText(status)
                if showsPortrait { partnerPortrait }
            }
            .onAppear { isStatusMoved = false }
            Group {
                if showsPortrait { partnerPortrait } else { Color.clear.frame(width: 0, height: 0) }
            }
            .onAppear { isStatusMoved = true }
        }
    }

    /// The avatar in the corner is the same face, so the line needs one of its own only without it.
    private var showsPortrait: Bool { hasPartnerAnswer && !avatarIsBeside }

    private func statusText(_ status: LocalizedStringResource) -> some View {
        Text(status)
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(Text(
                hasPartnerAnswer ? .dailyChallengePartnerHidden(participants.partnerName) : status))
    }

    private var partnerPortrait: some View {
        PaeoniaCoupleAvatar(
            mediaAssetID: participants.partnerProfilePhotoAssetID,
            name: participants.partnerName,
            tint: .paeoniaAccentPrimary,
            size: 32,
            isCurrentUser: false
        )
        .accessibilityHidden(true)
    }

    // MARK: - Another question

    private var skipButton: some View {
        ViewThatFits(in: .horizontal) {
            Button(action: onSkip) {
                Text(skipTitle ?? .dailyChallengeShuffleForBoth)
            }
            .buttonStyle(PaeoniaQuietButtonStyle(isLoading: isSkipping))
            // The style's own margin already keeps the words clear of the avatar.
            .padding(.trailing, avatarIsBeside ? -PaeoniaSpacing.space8 : 0)

            Button {
                // Only the words say that the partner gets a new question too.
                if skipTitle == nil { isConfirmingSkip = true } else { onSkip() }
            } label: {
                Image(systemName: skipTitle == nil ? "shuffle" : "forward.end")
                    .font(.system(size: 16, weight: .semibold))
                    .modifier(PaeoniaButtonLoadingModifier(isLoading: isSkipping, spinnerColor: .paeoniaTextSecondary))
            }
            .buttonStyle(PaeoniaGlassCircleButtonStyle(face: 40))
            .accessibilityLabel(Text(skipTitle ?? .dailyChallengeShuffleForBoth))
        }
        .disabled(isSkipDisabled || isSkipping)
        .accessibilityIdentifier("daily.flow.skip")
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
