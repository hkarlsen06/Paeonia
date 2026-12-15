import SwiftUI

/// The parts of one revealed answer, without a heading or background, so both the
/// answer blocks and the chat's answer bubbles can show it.
struct DailyAnswerContent: View {
    let detail: DailyQuestionAnswerDetail
    var participants = DailyChallengeParticipants()
    var mediaKind: DailyChallengeAnswerKind = .photo

    var body: some View {
        // A combined answer can carry several parts at once, so each present part is
        // shown — media first, then a partner pick, then the text caption beneath.
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            if detail.unreadable == true {
                Text(.dailyAnswerUnavailableHere)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else if detail.canViewAnswer, let mediaAssetID = detail.mediaAssetIDs.first {
                answerMedia(mediaAssetID)
                DailyMediaAccessibilityText(
                    text: detail.mediaAccessibilityText, isVoice: mediaKind == .voice,
                    editingTarget: detail.isOwnAnswer && detail.answerUserID == participants.currentUserID
                        ? .daily(answerID: detail.answerID) : nil
                )
            }

            if let selectedUserID = detail.selectedUserID {
                // A partner-choice answer reveals as the chosen person's avatar and
                // name — the same avatar shown while answering.
                DailyChosenPersonView(
                    option: participants.option(for: selectedUserID),
                    fallbackName: participants.name(for: selectedUserID)
                )
            }

            if let optionLabel = detail.selectedOptionLabel {
                DailyPickedOptionView(label: optionLabel)
            }

            if let textBody = detail.textBody, !textBody.isEmpty {
                Text(textBody)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                    .dailyRevealMorphPart(.answerText)
            }
        }
    }

    @ViewBuilder
    private func answerMedia(_ mediaAssetID: UUID) -> some View {
        if mediaKind == .voice {
            DailyVoicePlaybackView(source: .mediaAsset(
                mediaAssetID, context: .init(.voice, parentID: detail.answerID, authorID: detail.answerUserID)
            ))
        } else {
            DailyAnswerImageView(
                mediaAssetID: mediaAssetID, context: detail.photoContext,
                authoredDescription: detail.mediaAccessibilityText
            )
            .dailyRevealMorphPart(.answerPhoto)
        }
    }
}

/// A revealed pick-one-of-two answer: the picked option, above its why line.
private struct DailyPickedOptionView: View {
    let label: String

    var body: some View {
        Label {
            Text(verbatim: label)
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
        } icon: {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.paeoniaSuccess)
                .accessibilityHidden(true)
        }
    }
}

/// A revealed partner-choice answer: the chosen person's avatar beside their name,
/// using the same avatar component as the picker shown while answering.
private struct DailyChosenPersonView: View {
    let option: DailyChallengeParticipants.Option?
    let fallbackName: String

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            PaeoniaCoupleAvatar(
                mediaAssetID: option?.profilePhotoAssetID,
                name: option?.avatarName ?? fallbackName,
                tint: (option?.isCurrentUser ?? false) ? .paeoniaMe : .paeoniaPartner,
                size: 44,
                isCurrentUser: option?.isCurrentUser ?? false
            )

            Text(option?.label ?? fallbackName)
                .font(PaeoniaTypography.body.weight(.semibold))
                .foregroundStyle(.paeoniaTextPrimary)
        }
    }
}

/// The two-person picker for a partner-choice question: tap your avatar or your
/// partner's. The chosen person's photo (or initials) gets a green ring and a
/// checkmark. Tap again to clear the choice. The Send/Save action lives in the
/// flow's bottom bar like the text composer.
struct DailyPartnerChoicePicker: View {
    let options: [DailyChallengeParticipants.Option]
    let selection: UUID?
    let onSelect: (UUID?) -> Void

    @ScaledMetric(relativeTo: .body) private var avatarSize: CGFloat = 64
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.dailyAnswerComposerColors) private var colors

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space12))
        layout {
            ForEach(options) { option in
                avatarOption(option)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
    }

    private func avatarOption(_ option: DailyChallengeParticipants.Option) -> some View {
        let isSelected = option.id == selection
        return Button {
            PaeoniaHaptics.selection()
            onSelect(isSelected ? nil : option.id)
        } label: {
            VStack(spacing: PaeoniaSpacing.space12) {
                PaeoniaCoupleAvatar(
                    mediaAssetID: option.profilePhotoAssetID,
                    name: option.avatarName,
                    tint: option.isCurrentUser ? .paeoniaMe : .paeoniaPartner,
                    size: min(avatarSize, 84), isCurrentUser: option.isCurrentUser,
                    selectionRing: isSelected ? colors.accent : .clear
                )

                HStack(spacing: PaeoniaSpacing.space8) {
                    Text(option.label)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .multilineTextAlignment(.center)
                        .foregroundStyle(isSelected ? colors.foreground : colors.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(isSelected ? colors.accent : colors.secondary)
                        .contentTransition(.opacity)
                        .accessibilityHidden(true)
                }
            }
            .padding(PaeoniaSpacing.space8)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(
                isSelected ? colors.selected : colors.control,
                in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius12)
            )
        }
        .buttonStyle(.paeoniaPressableCard)
        .animation(PaeoniaMotion.buttonPress, value: isSelected)
        .accessibilityLabel(Text(option.label))
        .accessibilityHint(Text(.dailyChallengePickClearHint), isEnabled: isSelected)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

}

struct DailyUnsupportedAnswerMessage: View {
    let answerKinds: [DailyChallengeAnswerKind]

    var body: some View {
        Text(message)
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var message: LocalizedStringResource {
        if answerKinds == [.photo] {
            return .dailyChallengeNeedsPhotoMessage
        }

        if answerKinds == [.voice] {
            return .dailyChallengeNeedsVoiceMessage
        }

        return .dailyChallengeUnsupportedAnswerMessage
    }
}
