import SwiftUI

/// The couple chat ("Just us"), pinned above everything else on the Chats tab. The partner's face,
/// the newest message after its sender's avatar, or a line that invites the first message.
/// It glows while a message from the partner waits, like the other cards that need this person.
/// It reads the phone's chat summaries, so it is complete on the first frame.
struct CoupleChatCard: View {
    let participants: DailyChallengeParticipants
    /// The chat once someone has written in it.
    let summary: ThreadChatSummary?
    let isUnread: Bool
    let onOpen: () -> Void

    @ScaledMetric(relativeTo: .body) private var scaledAvatarSize: CGFloat = 64
    private var avatarSize: CGFloat { min(scaledAvatarSize, 88) }
    @ScaledMetric(relativeTo: .title3) private var titleIconGap = PaeoniaSpacing.space4
    @Environment(\.avatarStyling) private var avatarStyling
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private let shape = RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)

    var body: some View {
        Button(action: onOpen) { card }
            .buttonStyle(.paeoniaPressableCard)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("chats.coupleChat")
    }

    private var card: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space12) {
                    avatar
                    textContent
                }
            } else {
                HStack(spacing: PaeoniaSpacing.space16) {
                    avatar
                    textContent
                }
            }
        }
        .padding(PaeoniaSpacing.cardContentPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
        .paeoniaCardSurface(in: shape, fill: background, needsAttention: isUnread)
        .contentShape(shape)
    }

    /// The name and the time, then the newest message with the icon, like the cards below it.
    private var textContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            if dynamicTypeSize.isAccessibilitySize {
                title
                timestampText
            } else {
                HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8) {
                    title
                        .frame(maxWidth: .infinity, alignment: .leading)
                    timestampText
                        .fixedSize()
                }
            }
            HStack(alignment: .lastTextBaseline, spacing: PaeoniaSpacing.space12) {
                previewText
                    .font(isUnread ? PaeoniaTypography.bodyEmphasis : PaeoniaTypography.body)
                    .foregroundStyle(isUnread ? Color.paeoniaTextPrimary : Color.paeoniaTextSecondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                ChatRowAccessory(isUnread: isUnread, status: status)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// The icon reads as part of the name, in the same color and a word space before it.
    private var title: some View {
        HStack(alignment: .firstTextBaseline, spacing: titleIconGap) {
            Image(systemName: "bubble.left.and.heart.bubble.right.fill")
                .imageScale(.small)
                .accessibilityHidden(true)
            Text(.chatsCoupleChatTitle)
        }
        .font(PaeoniaTypography.collectionTitle)
        .foregroundStyle(.paeoniaTextPrimary)
    }

    @ViewBuilder
    private var timestampText: some View {
        if let timestamp {
            Text(verbatim: timestamp)
                .font(PaeoniaTypography.caption)
                .monospacedDigit()
                .foregroundStyle(.paeoniaTextSecondary)
        }
    }

    private var timestamp: String? {
        summary?.lastMessageAt.map(ChatRowTimestamp.text(for:))
    }

    /// The newest message after its sender's avatar. A call and the line that invites the first
    /// message have no sender.
    @ViewBuilder
    private var previewText: some View {
        if let summary, let text = summary.lastMessagePreview, summary.lastMessageCall == nil {
            AuthorLine(
                participants.author(isCurrentUser: isLastMessageOwn), Text(verbatim: text), spoken: previewLine
            )
        } else {
            Text(verbatim: previewLine)
        }
    }

    private var status: ThreadChatStatus? {
        participants.currentUserID.flatMap { summary?.status(for: $0, isUnread: isUnread) }
    }

    private var isLastMessageOwn: Bool {
        summary?.lastMessageSenderUserID == participants.currentUserID
    }

    /// The card blends toward both partners' petal colors, so it reads as the couple's own place
    /// and not as one more question. The pink border stays reserved for "waiting for you".
    private var background: some ShapeStyle {
        LinearGradient(
            colors: [
                Color.paeoniaSurfaceSecondary.mix(with: .paeoniaMe, by: 0.24),
                Color.paeoniaSurfaceSecondary.mix(with: .paeoniaPartner, by: 0.2),
            ],
            startPoint: .topLeading,
            endPoint: .bottomTrailing
        )
    }

    /// A photo with a frame takes the room a photo without one does, so the card's margin looks the
    /// same around both. Only the tips of a frame reach that far, so it gets a couple of points more.
    private var avatar: some View {
        let decoration = avatarStyling?.decorations.partner ?? .none
        let photo = min(avatarSize, (avatarSize + PaeoniaSpacing.space4) / (1 + 2 * decoration.outset))
        return PaeoniaDecoratedAvatar(
            mediaAssetID: participants.partnerProfilePhotoAssetID,
            name: participants.partnerName,
            tint: .paeoniaPartner,
            size: photo,
            decoration: decoration
        )
        .frame(width: avatarSize, height: avatarSize)
        .accessibilityHidden(true)
    }

    /// What VoiceOver reads: "Robin: Miss you" for the newest message, or the line that invites the first one. A call
    /// reads as its row does, such as "Missed call" or "Call · 12 min".
    private var previewLine: String {
        guard let summary, let text = summary.lastMessagePreview else {
            return String(localized: .chatsCoupleChatEmpty(participants.partnerName))
        }
        if let call = summary.lastMessageCall {
            return call.title(isFromCurrentUser: isLastMessageOwn)
        }
        let name = isLastMessageOwn
            ? String(localized: .chatsCoupleChatYou)
            : participants.partnerName
        return String(localized: .chatsCoupleChatPreview(name, text))
    }

    private var accessibilityLabel: Text {
        var parts = [String(localized: .chatsCoupleChatAccessibilityLabel(participants.partnerName))]
        if isUnread { parts.append(String(localized: .dailyChatCardUnreadTitle(participants.partnerName))) }
        parts.append(previewLine)
        if let spoken = status?.spoken(partnerName: participants.partnerName) { parts.append(spoken) }
        if let timestamp { parts.append(timestamp) }
        return Text(verbatim: parts.joined(separator: ". "))
    }
}
