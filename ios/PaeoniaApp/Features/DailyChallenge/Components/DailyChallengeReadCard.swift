import SwiftUI

/// A "saved, sending" answer to keep visible in a read overview while it finishes
/// sending: a photo/voice note plays from its staged bytes, a partner pick and/or text
/// caption show what was chosen or written. Any combination can be present.
nonisolated struct DailySendingPreview: Equatable, Hashable, Sendable {
    var mediaKind: DailyChallengeAnswerKind = .photo
    var mediaData: Data?
    var voiceDurationMs: Int?
    var partnerChoiceName: String?
    var text: String?
    var mediaAccessibilityText: String?
    var isHeldOnPhone = false
}

/// A short row for one question in a list: the question, who has answered, and what
/// happens next. The answers themselves live on the question's own page, so tapping
/// a row you have answered opens that page, where the answers start the chat.
///
/// A question the partner answered that the user can still answer opens the answer flow
/// instead, and is the zoom source for it. A row whose answer is still saving shows what
/// was saved.
struct DailyChallengeReadCard: View {
    let question: DailyChallengeQuestion
    var participants = DailyChallengeParticipants()
    var sending: DailySendingPreview?
    var zoomNamespace: Namespace.ID?
    var isHighlighted = false
    var onAnswer: () -> Void = {}
    var preview: DailyRowPreview?
    var activityDate: Date?
    var hasUnreadChat = false
    /// The user can read the partner's answer and hasn't seen it yet.
    var hasNewPartnerAnswer = false
    /// Opens the question's page. Only a question the user has answered has one.
    var onOpen: (() -> Void)?
    /// The topic's name, for a topic question listed with the daily ones.
    var topicTitle: String?
    /// Today's completed question stays at the top, with earlier unanswered questions below it.
    var completionState: DailyChallengeCardState?
    var onOpenPartnerQuestion: (UUID) -> Void = { _ in }

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// A question the partner answered that the user can still answer to reveal the
    /// reply. When sending, the row shows the "saved, sending" preview instead, so this
    /// stays false.
    private var isAnswerable: Bool {
        sending == nil && question.isAwaitingCurrentUserAnswer
    }

    private var opensPage: Bool {
        (question.hasOwnAnswer || isUnread || sending != nil) && onOpen != nil
    }

    private var isUnread: Bool {
        hasUnreadChat && question.isChatAvailable
    }

    /// Something from the partner to look at: a chat message or their answer.
    private var isNew: Bool {
        isUnread || (hasNewPartnerAnswer && question.isChatAvailable)
    }

    var body: some View {
        PaeoniaCard(padding: 0, surface: isAnswerable ? .partnerWaiting : isNew ? .attention : .tile) {
            VStack(alignment: .leading, spacing: 0) {
                cardAction
                if let completionState, !completionState.lockedPartnerQuestions.isEmpty {
                    LockedPartnerQuestionRows(
                        state: completionState,
                        partnerName: participants.partnerName,
                        partnerPhotoAssetID: participants.partnerProfilePhotoAssetID,
                        onOpen: onOpenPartnerQuestion
                    )
                    .padding(.horizontal, PaeoniaSpacing.cardContentPadding)
                    .padding(.bottom, PaeoniaSpacing.cardContentPadding)
                }
            }
        }
        .zoomSource(question.id, in: isAnswerable ? zoomNamespace : nil)
        .overlay {
            if isHighlighted {
                RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
                    .strokeBorder(.paeoniaAccentPrimary, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
    }

    private var cardAction: some View {
        Group {
            if isAnswerable {
                Button(action: onAnswer) { card }
                    .buttonStyle(.paeoniaPressableRow)
            } else if opensPage, let onOpen {
                Button(action: onOpen) { card }
                    .buttonStyle(.paeoniaPressableRow)
            } else {
                card
            }
        }
        .accessibilityIdentifier(
            completionState != nil || (question.isCurrentDay && (question.hasOwnAnswer || sending != nil))
                ? "daily.done.openConversation" : "daily.question.\(question.id.uuidString)"
        )
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            if completionState != nil {
                completionLabel
            }
            if let sending, completionState == nil {
                questionHeading
                DailySendingAnswerView(
                    mediaKind: sending.mediaKind,
                    mediaData: sending.mediaData,
                    voiceDurationMs: sending.voiceDurationMs,
                    partnerChoiceName: sending.partnerChoiceName,
                    text: sending.text,
                    mediaAccessibilityText: sending.mediaAccessibilityText
                )
            } else if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    questionHeading
                    previewText
                }
                statusRow
            } else {
                columns
            }
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var questionHeading: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            topicTitleText
            if dynamicTypeSize.isAccessibilitySize {
                activityDateText
                promptText
            } else {
                HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8) {
                    promptText
                    activityDateText
                        .fixedSize()
                }
            }
        }
    }

    private var promptText: some View {
        Text(question.prompt)
            .font(PaeoniaTypography.bodyEmphasis)
            .foregroundStyle(.paeoniaTextPrimary)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder
    private var topicTitleText: some View {
        if let topicTitle {
            Text(verbatim: topicTitle)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
        }
    }

    @ViewBuilder
    private var activityDateText: some View {
        if let activityDate {
            Text(verbatim: ChatRowTimestamp.text(for: activityDate))
                .font(PaeoniaTypography.caption)
                .monospacedDigit()
                .foregroundStyle(.paeoniaTextSecondary)
        }
    }

    @ViewBuilder
    private var columns: some View {
        if let shortStatusText {
            answerStageRow(shortStatusText)
        } else {
            chatStageRows
        }
    }

    /// Until both answers are in and seen: who has answered and what's next on the left, the
    /// question on the right, and the date over the chevron at the edge, so the card is only
    /// as tall as the question.
    private func answerStageRow(_ status: Text) -> some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            answerersColumn(status)
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                topicTitleText
                HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8) {
                    promptText
                    VStack(alignment: .trailing, spacing: PaeoniaSpacing.space8) {
                        activityDateText
                        accessory
                    }
                    .fixedSize()
                }
                previewText
            }
        }
    }

    /// Once both answers are in and seen, the question and the chat's newest message get the
    /// whole width.
    private var chatStageRows: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            questionHeading
            HStack(alignment: .lastTextBaseline, spacing: PaeoniaSpacing.space12) {
                chatLine
                    .font(isUnread ? PaeoniaTypography.bodyEmphasis : PaeoniaTypography.body)
                    .foregroundStyle(isUnread ? Color.paeoniaTextPrimary : Color.paeoniaTextSecondary)
                    .lineLimit(2)
                Spacer(minLength: 0)
                accessory
            }
        }
    }

    /// The chat's newest message, else what the row says about the question.
    @ViewBuilder
    private var chatLine: some View {
        if let preview = visiblePreview {
            // Unread shows only as the bold message and the dot, so VoiceOver hears it in words.
            previewLine(preview, spoken: chatLineLabel(preview))
        } else if let statusText {
            statusText
        }
    }

    @ViewBuilder
    private var previewText: some View {
        if let preview = visiblePreview, !isAnswerable {
            previewLine(preview, spoken: spokenLine(preview))
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                // The status beside it already says the partner answered.
                .accessibilityHidden(preview.isSealed)
        }
    }

    /// Who has answered and a word or two on what's next, in the column where a memory's,
    /// story's or game's card has its photo. VoiceOver reads the whole sentence instead.
    private func answerersColumn(_ status: Text) -> some View {
        let isProminent = isNew || isAnswerable
        return VStack(spacing: PaeoniaSpacing.space4) {
            DailyAnswerersView(question: question, participants: participants, hasPendingOwnAnswer: sending != nil)
            status
                .font(isProminent ? PaeoniaTypography.caption.weight(.semibold) : PaeoniaTypography.caption)
                .foregroundStyle(isProminent ? Color.paeoniaTextPrimary : Color.paeoniaTextSecondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(width: SubjectConversationCard.photoSize)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(statusText ?? status)
    }

    private var completionLabel: some View {
        Label {
            Text(.dailyChallengeHomeCompleteTitle)
        } icon: {
            Image(systemName: "checkmark.circle.fill")
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(.paeoniaSuccess)
    }

    /// The avatars and the whole status sentence on their own lines, for the largest text
    /// sizes, where the short status would not fit under the avatars.
    private var statusRow: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            HStack {
                DailyAnswerersView(question: question, participants: participants, hasPendingOwnAnswer: sending != nil)
                Spacer(minLength: PaeoniaSpacing.space12)
                accessory
            }
            if let statusText {
                statusText
                    .font(isNew ? PaeoniaTypography.bodyEmphasis : PaeoniaTypography.caption)
                    .foregroundStyle(isNew ? Color.paeoniaTextPrimary : Color.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var accessory: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            if isNew {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: 10, height: 10)
            }
            if isAnswerable || opensPage {
                Image(systemName: "chevron.right")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Status

extension DailyChallengeReadCard {
    fileprivate var visiblePreview: DailyRowPreview? {
        preview?.body.trimmedNonEmpty == nil ? nil : preview
    }

    fileprivate func previewLine(_ preview: DailyRowPreview, spoken: String) -> some View {
        SealedAnswerText(
            preview: preview, author: participants.author(isCurrentUser: preview.isOwn), spoken: spoken
        )
    }

    fileprivate func spokenLine(_ preview: DailyRowPreview) -> String {
        preview.isSealed
            ? String(localized: .dailyChallengeRowNewPartnerAnswer(participants.partnerName)) : preview.spokenText
    }

    fileprivate func chatLineLabel(_ preview: DailyRowPreview) -> String {
        let line = spokenLine(preview)
        guard isUnread else { return line }
        return "\(String(localized: .dailyChatCardUnreadTitle(participants.partnerName))). \(line)"
    }

    /// What the row says about the question, in the order the cases can happen. Nothing once
    /// both answered and the chat's newest message already shows above.
    private var statusText: Text? {
        if isAnswerable {
            return Text(.dailyChallengePartnerHiddenMessage(participants.partnerName))
        }
        if isUnread { return Text(.dailyChatCardUnreadTitle(participants.partnerName)) }
        if sending != nil {
            return Text(question.hasPartnerAnswer
                ? .dailyChallengePartnerHidden(participants.partnerName)
                : .dailyChallengeRowWaiting(participants.partnerName))
        }
        guard question.hasOwnAnswer else { return Text(.dailyChallengeNotAnswered) }
        guard question.hasPartnerAnswer else { return Text(.dailyChallengeRowWaiting(participants.partnerName)) }
        guard question.hasRevealedPartnerAnswer else {
            return Text(.dailyChallengePartnerHidden(participants.partnerName))
        }
        if isNew { return Text(.dailyChallengeRowNewPartnerAnswer(participants.partnerName)) }
        return visiblePreview == nil ? Text(.dailyChallengeRowBothAnswered) : nil
    }

    /// `statusText` in a word or two while the answers are still coming in or unseen. Nothing
    /// once both answers are in and seen, when the row is about the chat instead.
    private var shortStatusText: Text? {
        if isAnswerable { return Text(.dailyChallengeRowShortYourTurn) }
        if isUnread { return nil }
        if sending != nil { return Text(.dailyChallengeRowShortSending) }
        guard question.hasOwnAnswer else { return Text(.dailyChallengeRowShortYourTurn) }
        guard question.hasPartnerAnswer else { return Text(.dailyChallengeRowShortWaiting) }
        if !question.hasRevealedPartnerAnswer || isNew { return Text(.dailyChallengeRowShortNewAnswer) }
        return nil
    }
}

/// Both people's avatars side by side. Whoever has answered gets a check and full
/// color; whoever hasn't is faded.
private struct DailyAnswerersView: View {
    let question: DailyChallengeQuestion
    let participants: DailyChallengeParticipants
    var hasPendingOwnAnswer = false

    /// Two side by side fill the width of a photo on a memory's or story's card.
    private let size: CGFloat = 26

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            avatar(
                photo: participants.currentProfilePhotoAssetID,
                name: participants.currentDisplayName ?? String(localized: .dailyChallengeChoiceYou),
                tint: .paeoniaMe,
                isCurrentUser: true,
                answered: question.hasOwnAnswer || hasPendingOwnAnswer
            )
            avatar(
                photo: participants.partnerProfilePhotoAssetID,
                name: participants.partnerName,
                tint: .paeoniaPartner,
                isCurrentUser: false,
                answered: question.hasPartnerAnswer
            )
        }
        .accessibilityHidden(true)
    }

    private func avatar(photo: UUID?, name: String, tint: Color, isCurrentUser: Bool, answered: Bool) -> some View {
        PaeoniaCoupleAvatar(mediaAssetID: photo, name: name, tint: tint, size: size, isCurrentUser: isCurrentUser)
            .opacity(answered ? 1 : PaeoniaShade.dense.rawValue)
            .overlay(alignment: .bottomTrailing) {
                if answered {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.paeoniaSuccess)
                        .background(.paeoniaSurfacePrimary, in: Circle())
                        .offset(x: 2, y: 2)
                        .accessibilityHidden(true)
                }
            }
    }
}
