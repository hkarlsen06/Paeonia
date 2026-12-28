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

    var showsMedia: Bool { mediaData != nil }
}

/// A short row for one question in a list: the question, who has answered, and what
/// happens next. The answers themselves live on the question's own page, so tapping
/// a row you have answered opens that page, where the answers start the chat.
///
/// A question the partner answered that the user can still answer opens the answer flow
/// instead, and is the zoom source for it. A row whose answer is still saving looks as it
/// does once it is saved.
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

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var iconRoom: CGFloat = 26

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
            cardAction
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
            question.isCurrentDay && (question.hasOwnAnswer || sending != nil)
                ? "daily.done.openConversation" : "daily.question.\(question.id.uuidString)"
        )
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                    questionHeading
                    previewText(lines: nil)
                }
                sendingMedia
                statusRow
            } else {
                stageRows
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
        promptText(Text(question.prompt))
    }

    private func promptText(_ text: Text) -> some View {
        text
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

    /// Who has answered, what's next and the date on one line, then the question over the whole width,
    /// then the answer or the chat's newest message with the icon. Without one, the icon goes after
    /// the question's last word, so the card is only as tall as the question.
    private var stageRows: some View {
        let hasPreviewLine = visiblePreview != nil && !isAnswerable
        return VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            HStack(spacing: PaeoniaSpacing.space8) {
                answerers
                if shortStatusText == nil { topicTitleText.lineLimit(1) }
                Spacer(minLength: 0)
                activityDateText
                    .fixedSize()
                    // VoiceOver reads the question before its date.
                    .accessibilitySortPriority(-1)
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                if shortStatusText != nil { topicTitleText }
                if isAnswerable {
                    promptWithIcon
                } else {
                    HStack(alignment: .lastTextBaseline, spacing: PaeoniaSpacing.space12) {
                        promptText
                        if !hasPreviewLine { accessory }
                    }
                }
                if hasPreviewLine {
                    chatLineLayout {
                        chatLine
                            .frame(maxWidth: .infinity, alignment: .leading)
                        accessory
                    }
                    .accessibilitySortPriority(-2)
                }
            }
            sendingMedia
                .accessibilitySortPriority(-2)
        }
    }

    /// The question with the icon in the card's corner. An empty picture after the last word keeps
    /// only that line clear of the icon, so the question wraps as it does without one.
    private var promptWithIcon: some View {
        // swiftlint:disable:next accessibility_label_for_image
        let room = Text(Image(size: CGSize(width: iconRoom, height: 1)) { _ in })
        return ZStack(alignment: Alignment(horizontal: .trailing, vertical: .lastTextBaseline)) {
            promptText(Text("\(Text(verbatim: question.prompt))\u{A0}\(room)"))
                .accessibilityLabel(Text(verbatim: question.prompt))
            accessory
        }
    }

    /// An answer's line keeps the height it has without the icon, and a message's wraps beside it.
    private var chatLineLayout: AnyLayout {
        visiblePreview?.isAnswer == true
            ? AnyLayout(TextBesideIconLayout(spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(alignment: .lastTextBaseline, spacing: PaeoniaSpacing.space12))
    }

    /// A photo or voice note that is still sending, from the phone's own copy.
    @ViewBuilder
    private var sendingMedia: some View {
        if let sending, sending.showsMedia {
            DailySendingAnswerView(preview: sending)
        }
    }

    private var accessory: some View {
        ChatRowAccessory(isUnread: isNew, status: chatStatus)
    }

    /// An answer on one line, or once both answers are in and seen, the chat's newest message on two.
    @ViewBuilder
    private var chatLine: some View {
        if let preview = visiblePreview {
            // Unread shows only as the bold message and the dot, so VoiceOver hears it in words.
            previewLine(preview, spoken: chatLineLabel(preview))
                .font(isUnread ? PaeoniaTypography.bodyEmphasis : PaeoniaTypography.body)
                .foregroundStyle(isUnread ? Color.paeoniaTextPrimary : Color.paeoniaTextSecondary)
                .lineLimit(shortStatusText == nil ? 2 : 1)
                // The status over it already says the partner answered.
                .accessibilityHidden(preview.isSealed && !isUnread)
        }
    }

    @ViewBuilder
    private func previewText(lines: Int?) -> some View {
        if let preview = visiblePreview, !isAnswerable {
            previewLine(preview, spoken: spokenLine(preview))
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextSecondary)
                .lineLimit(lines)
                // The status beside it already says the partner answered.
                .accessibilityHidden(preview.isSealed)
        }
    }

    /// Who has answered and what's next, in a word or two when the whole sentence has no room
    /// beside the date. VoiceOver always reads the sentence. Once both answers are in and seen,
    /// the two ticks say it.
    private var answerers: some View {
        let isProminent = isNew || isAnswerable
        return HStack(spacing: PaeoniaSpacing.space8) {
            answererAvatars
            if let shortStatusText {
                ViewThatFits(in: .horizontal) {
                    if let statusText { statusText }
                    shortStatusText
                }
                .lineLimit(1)
                .font(isProminent ? PaeoniaTypography.caption.weight(.semibold) : PaeoniaTypography.caption)
                .foregroundStyle(isProminent ? Color.paeoniaTextPrimary : Color.paeoniaTextSecondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(shortStatusText == nil
            ? Text(.dailyChallengeRowBothAnswered) : statusText ?? Text(verbatim: ""))
    }

    private var answererAvatars: some View {
        DailyAnswerersView(question: question, participants: participants, hasPendingOwnAnswer: sending != nil)
    }

    /// The avatars and the whole status sentence on their own lines, for the largest text
    /// sizes, where the short status would not fit under the avatars.
    private var statusRow: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
            HStack {
                answererAvatars
                    .accessibilityElement()
                    .accessibilityLabel(Text(.dailyChallengeRowBothAnswered))
                    .accessibilityHidden(statusText != nil)
                Spacer(minLength: PaeoniaSpacing.space12)
                accessory
                    // Large text makes the icon taller than the avatars. An answer's card had none
                    // before, so the icon stands out over the line instead of making the card taller.
                    .frame(height: isAnswerable || visiblePreview?.isAnswer == true ? DailyAnswerersView.size : nil)
            }
            if let statusText {
                statusText
                    .font(isNew ? PaeoniaTypography.bodyEmphasis : PaeoniaTypography.caption)
                    .foregroundStyle(isNew ? Color.paeoniaTextPrimary : Color.paeoniaTextSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

// MARK: - Status

extension DailyChallengeReadCard {
    fileprivate var visiblePreview: DailyRowPreview? {
        if let sending {
            guard !sending.showsMedia, let body = (sending.text?.trimmedNonEmpty ?? sending.partnerChoiceName)
            else { return nil }
            return DailyRowPreview(
                isOwn: true, sender: String(localized: .chatsCoupleChatYou), body: body, isSealed: false
            )
        }
        return preview?.body.trimmedNonEmpty == nil ? nil : preview
    }

    /// The icon for the newest message or answer. Nothing while the user's answer is still on
    /// this phone. The partner's answer the user can't read yet is new until they answer too.
    fileprivate var chatStatus: ThreadChatStatus? {
        guard sending == nil else { return nil }
        return isAnswerable ? .received : visiblePreview?.status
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
    /// once both answers are in and seen, when the ticks say it and the row is about the chat.
    private var shortStatusText: Text? {
        if isAnswerable { return Text(.dailyChallengeRowShortYourTurn) }
        if isUnread { return nil }
        if sending != nil {
            return Text(question.hasPartnerAnswer ? .dailyChallengeRowShortNewAnswer : .dailyChallengeRowShortWaiting)
        }
        guard question.hasOwnAnswer else { return Text(.dailyChallengeRowShortYourTurn) }
        guard question.hasPartnerAnswer else { return Text(.dailyChallengeRowShortWaiting) }
        if !question.hasRevealedPartnerAnswer || isNew { return Text(.dailyChallengeRowShortNewAnswer) }
        return nil
    }
}

/// One text with an icon at its end, on the text's last line. The text gives up width to the icon
/// and keeps the height it has alone, so it shortens where it would have wrapped once more.
private struct TextBesideIconLayout: Layout {
    let spacing: CGFloat

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        guard let text = subviews.first?.sizeThatFits(ProposedViewSize(width: proposal.width, height: nil))
        else { return .zero }
        return CGSize(width: proposal.width ?? text.width, height: text.height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        guard let text = subviews.first else { return }
        let icon = subviews.dropFirst().first
        let iconSize = icon?.dimensions(in: .unspecified)
        let textSize = ProposedViewSize(
            width: bounds.width - (iconSize.map { $0.width + spacing } ?? 0), height: bounds.height
        )
        text.place(at: bounds.origin, proposal: textSize)
        guard let icon, let iconSize else { return }
        let baseline = text.dimensions(in: textSize)[.lastTextBaseline]
        icon.place(
            at: CGPoint(x: bounds.maxX - iconSize.width, y: bounds.minY + baseline - iconSize[.lastTextBaseline]),
            proposal: .unspecified
        )
    }
}

/// Both people's avatars side by side. Whoever has answered gets a check and full
/// color; whoever hasn't is faded.
private struct DailyAnswerersView: View {
    let question: DailyChallengeQuestion
    let participants: DailyChallengeParticipants
    var hasPendingOwnAnswer = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    static let size: CGFloat = 26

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
        PaeoniaCoupleAvatar(mediaAssetID: photo, name: name, tint: tint, size: Self.size, isCurrentUser: isCurrentUser)
            .opacity(answered ? 1 : PaeoniaShade.dense.rawValue)
            .overlay(alignment: .bottomTrailing) {
                if answered {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.paeoniaSuccess)
                        .background(.paeoniaSurfacePrimary, in: Circle())
                        .offset(x: 2, y: 2)
                        .accessibilityHidden(true)
                        .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
                }
            }
            // The answer comes in while the card is on screen.
            .animation(reduceMotion ? PaeoniaMotion.buttonPress : PaeoniaMotion.squishRelease, value: answered)
    }
}
