import SwiftUI

/// One row of a chat: Paeonia's question, an answer, a message, a memory's or story's
/// header, or a memory's note. Ported from Tidex's chat row, so it has the same gestures. Swipe a message or an answer
/// toward the middle to reply, swipe left anywhere to slide the bubbles over and show
/// their times, and the row's corners join with the messages around it. Reactions sit
/// on the bubble's top corner.
struct ThreadChatMessageRow: View {
    private static let maximumBubbleWidth: CGFloat = 360
    static let avatarSize: CGFloat = 28
    /// Room above a bubble with reactions, so the badge clears what is above it.
    private static let reactionClearance: CGFloat = 14

    let row: ThreadChatRow
    let participants: DailyChallengeParticipants
    var isDeleting: (ThreadChatMessage) -> Bool = { _ in false }
    let isHighlighted: Bool
    /// The partner's answer just opened after the user answered, so it plays its reveal.
    var isRevealing = false
    /// The page's reveal, which the revealing answer and the pick card after it play from.
    var revealMoments: DailyChatRevealMoments?
    /// Nil when this row can't be replied to.
    let onReply: (() -> Void)?
    /// Puts an emoji on the message or answer. Nil on rows that can't get a reaction.
    var onReact: ((String) -> Void)?
    /// The user's own reaction on this row, for the VoiceOver actions.
    var ownReaction: String?
    /// The emoji the reaction row offers, recent picks first, for the VoiceOver actions.
    var reactionChoices: [String] = []
    let onRetry: () -> Void
    let onTapQuoted: (ThreadChatItemID) -> Void
    var onOpenAttachment: (ThreadChatAttachment) -> Void = { _ in }
    /// Opens the partner's unopened view-once photo or video.
    var onOpenViewOnce: (ThreadChatMessage) -> Void = { _ in }
    /// The namespace the view-once viewer zooms out of this row in. Nil leaves it on the cover's
    /// default transition.
    var viewOnceZoomNamespace: Namespace.ID?
    /// Holds the view-once files this row's card prepares.
    let viewOncePhotos: ThreadChatViewOncePhotos
    /// Opens the memory or story a header row shows. Nil leaves the header without a tap.
    var onOpenHeader: (() -> Void)?
    var onToggleGameResult: (GameChatResultReference) -> Void = { _ in }
    var onToggleGameRun: (GameChatResultRun) -> Void = { _ in }
    var onReplyGameResult: (GameChatResultReference) -> Void = { _ in }
    var onReloadGameResult: (GameChatResultReference) -> Void = { _ in }
    /// Read only by the row views, so a swipe redraws them and not the page around them.
    let timestampReveal: ThreadChatTimestampReveal

    @Environment(\.avatarStyling) private var avatarStyling
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @State var replySwipeOffset: CGFloat = 0
    @State var hasCrossedReplyThreshold = false
    @State var payloadLeading: CGFloat?

    var isCurrentUser: Bool { row.isCurrentUser }
    private var groupContext: ThreadChatGroupContext { row.groupContext }

    var body: some View {
        switch row.kind {
        case let .pendingAnswer(answer):
            DailyChatSendingAnswerRow(answer: answer)
        case let .partnerChoiceMatch(match, celebrates):
            PartnerChoiceMatchBanner(
                match: match, participants: participants, celebration: celebrates ? revealMoments : nil
            )
                .padding(.horizontal, PaeoniaSpacing.space12)
                .padding(.vertical, PaeoniaSpacing.space8)
        case let .waiting(waiting):
            DailyChatWaitingNote(waiting: waiting, partnerName: participants.partnerName)
        case let .subjectHeader(header):
            ThreadChatHeaderCard(header: header, onOpen: onOpenHeader)
        case let .gameResult(card):
            GameChatResultRow(card: card, participants: participants, onToggle: { onToggleGameResult(card.reference) },
                onReply: { onReplyGameResult(card.reference) }, onRetry: { onReloadGameResult(card.reference) })
        case let .gameResultRun(run): GameChatResultRunRow(run: run, onToggle: { onToggleGameRun(run) })
        case let .message(message) where message.call != nil:
            // A tap on a reply's quote of the call lands here and lights the row up like a message.
            ThreadChatCallRow(message: message, isOwn: isCurrentUser)
                .background { if isHighlighted { ThreadChatHighlightFlash() } }
        case let .message(message) where message.talk != nil: ThreadChatTalkRow(message: message, isOwn: isCurrentUser)
        default:
            bubbleRow
        }
    }

    private var bubbleRow: some View {
        timestampRevealContainer {
            HStack(alignment: .top, spacing: PaeoniaSpacing.space8) {
                if !isCurrentUser {
                    avatarSlot
                        .frame(width: Self.avatarColumnWidth(avatarStyling?.decorations.partner ?? .none))
                }
                VStack(alignment: isCurrentUser ? .trailing : .leading, spacing: 3) {
                    payload
                    viewOnceNotes
                    if hasStatusLine {
                        statusLine
                    }
                }
            }
            .padding(.horizontal, PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity, alignment: isCurrentUser ? .trailing : .leading)
        }
        .padding(.top, groupContext.joinsPrevious ? 2 : PaeoniaSpacing.space4)
        .padding(.bottom, hasStatusLine ? 2 : (groupContext.joinsNext ? 2 : PaeoniaSpacing.space4))
        .background { if isHighlighted { ThreadChatHighlightFlash() } }
    }

    // MARK: - Payloads

    @ViewBuilder
    var payload: some View {
        switch row.kind {
        case let .question(prompt):
            bubble(fill: .paeoniaSurfaceSecondary) { ThreadChatQuestionText(prompt: prompt) }
                .accessibilityElement(children: .combine)
        case let .note(note):
            bubble(fill: bubbleFill) {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                    Label {
                        Text(note.isOwn ? .chatNoteYourTitle : .chatNotePartnerTitle(participants.partnerName))
                    } icon: {
                        Image(systemName: "note.text")
                    }
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(isCurrentUser ? Color.paeoniaTextSecondary : Color.paeoniaPartnerText)
                    messageText(note.body)
                }
            }
            .accessibilityElement(children: .combine)
        case let .answer(answer, mediaKind):
            replySwipeContainer {
                bubbleBody(fill: bubbleFill) {
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                        ThreadChatAnswerHeader(
                            answerID: answer.answerID,
                            isCurrentUser: isCurrentUser,
                            partnerName: participants.partnerName
                        )

                        DailyAnswerContent(detail: answer, participants: participants, mediaKind: mediaKind)
                    }
                }
                .overlay(alignment: isCurrentUser ? .topLeading : .topTrailing) { reactionBadge }
                .dailyChatAnswerReveal(isActive: isRevealing, moments: revealMoments, seed: row.id)
            }
            .padding(.top, reactionClearance)
            .frame(maxWidth: bubbleMaxWidth, alignment: isCurrentUser ? .trailing : .leading)
            .accessibilityElement(children: .contain)
            .accessibilityActions { itemAccessibilityActions }
        case .message(let message) where message.isDeleted:
            ThreadChatDeletedNote(
                isPending: isDeleting(message), wasRefused: message.deleteRefused == true,
                isCurrentUser: isCurrentUser,
                partnerName: participants.partnerName,
                shape: bubbleShape
            )
            .frame(maxWidth: bubbleMaxWidth, alignment: isCurrentUser ? .trailing : .leading)
            .accessibilityElement(children: .combine)
        case let .message(message):
            VStack(alignment: isCurrentUser ? .trailing : .leading, spacing: 2) {
                if let quoted = row.quotedPreview {
                    ThreadChatQuotedMessage(
                        preview: quoted,
                        isCurrentUser: isCurrentUser,
                        maxWidth: bubbleMaxWidth,
                        onTap: { onTapQuoted(quoted.target) }
                    )
                }
                // The width limit goes outside the swipe area, so the area is only as
                // wide as the bubble and the space beside it stays free for the times.
                replySwipeContainer {
                    Group {
                        if message.isViewOnce {
                            viewOncePayload(message)
                        } else if message.voice != nil {
                            voicePayload(message)
                        } else if let attachments = message.attachments, !attachments.isEmpty {
                            attachmentPayloads(attachments, message: message)
                        } else {
                            bubbleBody(fill: bubbleFill) {
                                senderAndTime(messageText(message.body))
                            }
                        }
                    }
                    .overlay(alignment: isCurrentUser ? .topLeading : .topTrailing) { reactionBadge }
                }
                .padding(.top, reactionClearance)
                .frame(maxWidth: bubbleMaxWidth, alignment: isCurrentUser ? .trailing : .leading)
            }
            .accessibilityElement(children: .contain)
            .accessibilityActions { itemAccessibilityActions }
        case .partnerChoiceMatch, .waiting, .subjectHeader, .pendingAnswer, .gameResult, .gameResultRun:
            EmptyView()
        case .typing:
            bubble(fill: ThreadChatBubbleMetrics.incoming) {
                PaeoniaTypingDots(diameter: 7)
                    .padding(.vertical, PaeoniaSpacing.space4)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(.dailyChatTyping(participants.partnerName)))
        }
    }

    private func voicePayload(_ message: ThreadChatMessage) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            if let source = voiceSource(message) {
                DailyVoicePlaybackView(source: source, fallbackDurationMs: message.voice?.durationMs)
            } else {
                Text(.dailyChatVoicePreview)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextSecondary)
            }
            DailyMediaAccessibilityText(
                text: message.voice?.transcript, isVoice: true,
                editingTarget: mediaEditingTarget(message: message, assetID: message.voice?.mediaAssetID)
            )
                .padding(PaeoniaSpacing.space8)
        }
        .frame(maxWidth: 300)
        .background(bubbleFill, in: bubbleShape)
    }

    private func voiceSource(_ message: ThreadChatMessage) -> DailyVoiceSource? {
        if let data = message.voice?.data { return .data(data) }
        return message.voice?.mediaAssetID.map(DailyVoiceSource.mediaAsset)
    }

    func bubble(fill: Color, @ViewBuilder content: () -> some View) -> some View {
        bubbleBody(fill: fill, content: content)
            .frame(maxWidth: bubbleMaxWidth, alignment: isCurrentUser ? .trailing : .leading)
    }

    /// A bubble as wide as its content. The caller limits its width.
    private func bubbleBody(fill: Color, @ViewBuilder content: () -> some View) -> some View {
        content()
            .padding(.horizontal, ThreadChatBubbleMetrics.horizontalInset)
            .padding(.vertical, ThreadChatBubbleMetrics.verticalInset)
            .background(fill, in: bubbleShape)
    }

    var bubbleFill: Color {
        isCurrentUser ? ThreadChatBubbleMetrics.outgoing : ThreadChatBubbleMetrics.incoming
    }

    private var bubbleMaxWidth: CGFloat {
        ThreadChatTimestampRevealResolver.contentMaxWidth(
            baseWidth: Self.maximumBubbleWidth,
            isCurrentUser: isCurrentUser
        )
    }

    var bubbleShape: UnevenRoundedRectangle {
        ThreadChatBubbleShape.shape(for: groupContext)
    }

    @ViewBuilder
    private var avatarSlot: some View {
        if case .question = row.kind {
            Image(.paeoniaMark)
                .resizable()
                .scaledToFit()
                .padding(PaeoniaSpacing.space4)
                .frame(width: Self.avatarSize, height: Self.avatarSize)
                .background(.paeoniaSurfaceSecondary, in: Circle())
                .padding(.top, 2)
                .accessibilityHidden(true)
        } else if groupContext.showsAvatar {
            PaeoniaCoupleAvatar(
                mediaAssetID: participants.partnerProfilePhotoAssetID,
                name: participants.partnerName,
                tint: .paeoniaPartner,
                size: Self.avatarSize,
                isCurrentUser: false
            )
            .padding(.top, 2)
            .accessibilityHidden(true)
        } else {
            Color.clear.frame(width: Self.avatarSize, height: Self.avatarSize)
        }
    }
}

extension ThreadChatMessageRow {
    // MARK: - Photos

    func mediaEditingTarget(message: ThreadChatMessage, assetID: UUID?) -> MediaAlternativeTarget? {
        guard message.senderUserID == participants.currentUserID, !message.isDeleted,
              !message.isUnsent, let assetID else { return nil }
        return .chat(messageID: message.id, mediaAssetID: assetID)
    }

    /// Each photo is its own bubble, stacked and joined into one group with the caption
    /// last, like Tidex's photo messages.
    func attachmentPayloads(_ attachments: [ThreadChatAttachment], message: ThreadChatMessage) -> some View {
        let caption = message.body
        let hasCaption = !caption.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let count = attachments.count + (hasCaption ? 1 : 0)
        return VStack(alignment: isCurrentUser ? .trailing : .leading, spacing: 2) {
            ForEach(Array(attachments.enumerated()), id: \.offset) { index, attachment in
                senderAndTime(Button {
                    onOpenAttachment(attachment)
                } label: {
                    ThreadChatAttachmentCard(
                        attachment: attachment,
                        size: ThreadChatAttachmentLayout.frameSize(for: attachment),
                        shape: ThreadChatBubbleShape.shape(for: payloadGroupContext(index: index, count: count)),
                        isCurrentUser: isCurrentUser
                    )
                })
                .buttonStyle(.paeoniaPressableCard)
                DailyMediaAccessibilityText(
                    text: attachment.accessibilityText, isVoice: false,
                    editingTarget: mediaEditingTarget(message: message, assetID: attachment.mediaAssetID)
                )
            }
            if hasCaption {
                messageText(caption)
                    .padding(.horizontal, ThreadChatBubbleMetrics.horizontalInset)
                    .padding(.vertical, ThreadChatBubbleMetrics.verticalInset)
                    .background(
                        bubbleFill,
                        in: ThreadChatBubbleShape.shape(for: payloadGroupContext(index: count - 1, count: count))
                    )
            }
        }
    }

    /// The corners of one part of a message with several parts, joined to the parts
    /// around it and to the message's own group.
    func payloadGroupContext(index: Int, count: Int) -> ThreadChatGroupContext {
        let joinsPrevious = groupContext.joinsPrevious || index > 0
        let joinsNext = index < count - 1 || groupContext.joinsNext
        let position: ThreadChatGroupPosition = switch (joinsPrevious, joinsNext) {
        case (false, false): .standalone
        case (false, true): .leading
        case (true, true): .middle
        case (true, false): .trailing
        }
        return ThreadChatGroupContext(position: position, isCurrentUser: isCurrentUser)
    }

    // MARK: - Reactions and actions

    /// The reactions on the bubble's top corner, pushed out past its edge.
    @ViewBuilder
    var reactionBadge: some View {
        if !row.reactions.isEmpty {
            ReactionBadge(reactions: row.reactions, participants: participants.reactionParticipants)
                .offset(x: isCurrentUser ? -PaeoniaSpacing.space8 : PaeoniaSpacing.space8, y: -12)
        }
    }

    var reactionClearance: CGFloat {
        row.reactions.isEmpty ? 0 : Self.reactionClearance
    }

    /// Reply and the quick reactions, for VoiceOver and Voice Control. The long-press
    /// menu offers the same.
    @ViewBuilder
    var itemAccessibilityActions: some View {
        if let onReply {
            Button(action: onReply) { Text(.dailyChatActionReply) }
        }
        if let onReact {
            ForEach(reactionChoices.filter { $0 != ownReaction }, id: \.self) { emoji in
                Button { onReact(emoji) } label: { Text(.reactionsAdd(emoji)) }
            }
            if let ownReaction {
                Button { onReact(ownReaction) } label: { Text(.reactionsRemove) }
            }
        }
    }

    // MARK: - Status

    private var isEdited: Bool {
        row.message?.editedAt != nil
    }

    private var hasStatusLine: Bool {
        row.status != nil || isEdited
    }

    /// Edited and delivery status share a line when they fit.
    private var statusLine: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: isCurrentUser ? .trailing : .leading, spacing: PaeoniaSpacing.space2))
            : AnyLayout(HStackLayout(spacing: 0))
        return layout {
            if isEdited {
                editedMark
            }
            if let status = row.status {
                statusView(status)
                if status == .failed {
                    Button(action: onRetry) {
                        Text(.commonTryAgain)
                            .font(PaeoniaTypography.caption.weight(.semibold))
                            .foregroundStyle(.paeoniaAccentPrimary)
                            .padding(.horizontal, PaeoniaSpacing.space4)
                            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.paeoniaPressableRow)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var editedMark: some View {
        Text(.dailyChatStatusEdited)
            .font(.caption2)
            .foregroundStyle(.paeoniaTextTertiary)
            .padding(.horizontal, PaeoniaSpacing.space4)
    }

    @ViewBuilder
    private func statusView(_ status: ThreadChatMessageStatus) -> some View {
        HStack(spacing: 3) {
            switch status {
            case .sending:
                ThreadChatSendingStatus(writtenAt: row.createdAt)
            case .sent:
                Image(systemName: "checkmark")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(.dailyChatStatusSent)
            case .read:
                Image(systemName: "checkmark.circle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.paeoniaSuccess)
                    .accessibilityHidden(true)
                Text(.dailyChatStatusRead)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.paeoniaErrorText)
                    .accessibilityHidden(true)
                Text(.dailyChatStatusFailed)
                    .foregroundStyle(.paeoniaErrorText)
            }
        }
        .font(.caption2)
        .foregroundStyle(.paeoniaTextTertiary)
        .padding(.horizontal, PaeoniaSpacing.space4)
    }
}

/// Paeonia's question in its bubble, under the app's name.
private struct ThreadChatQuestionText: View {
    let prompt: String

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
            Text(.appTitle)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaOrnament)
            Text(verbatim: prompt)
                .font(PaeoniaTypography.body)
                .foregroundStyle(.paeoniaTextPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .dailyRevealMorphPart(.question)
        }
    }
}
