import SwiftUI

/// A row for the chat about a memory or a story, in the same list as the question rows:
/// the photo, what it is ("Memory", "Robin's story"), its title or caption, and the newest
/// message. Tapping it opens the chat.
struct SubjectConversationCard: View {
    let conversation: SubjectConversation
    let people: StoryPeople
    let onOpen: () -> Void

    private static let photoSize: CGFloat = 56

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var header: ThreadChatHeader { conversation.header(people: people) }

    var body: some View {
        Button(action: onOpen) { card }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.conversation.\(conversation.id.uuidString.lowercased())")
    }

    private var card: some View {
        PaeoniaCard(surface: conversation.isUnread ? .attention : .tile) {
            HStack(alignment: .top, spacing: PaeoniaSpacing.space12) {
                thumbnail
                    .frame(width: Self.photoSize, height: Self.photoSize)
                    .accessibilityHidden(true)

                labels
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The photo, or for a memory with only notes, the Memories tab's mark.
    @ViewBuilder
    private var thumbnail: some View {
        if let game = header.gameSubject {
            GameChatThumbnail(kind: game.kind)
        } else if let media = header.media {
            MemoryMediaImageView(
                media: media.withoutDuration,
                height: Self.photoSize,
                cornerRadius: PaeoniaRadius.radius12,
                allowsViewing: false
            )
        } else {
            RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                .fill(.paeoniaSurfaceSecondary)
                .overlay {
                    Image(systemName: MainTab.memories.systemImage)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaMemory)
                        .accessibilityHidden(true)
                }
        }
    }

    /// Laid out like a question row: the title with the date on its first line, then the
    /// newest message, with the chevron on the last line.
    private var labels: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space4) {
                Text(verbatim: header.eyebrow)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaAccentPrimary)
                titleRow
            }
            HStack(alignment: .lastTextBaseline, spacing: PaeoniaSpacing.space12) {
                if let preview = conversation.summary.lastMessagePreview {
                    let name = conversation.summary.lastMessageSenderUserID == people.currentUserID
                        ? String(localized: .chatsCoupleChatYou) : people.partnerName
                    Text(.chatsCoupleChatPreview(name, preview))
                        .font(conversation.isUnread ? PaeoniaTypography.bodyEmphasis : PaeoniaTypography.body)
                        .foregroundStyle(conversation.isUnread ? Color.paeoniaTextPrimary : Color.paeoniaTextSecondary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                }
                Spacer(minLength: 0)
                accessory
            }
        }
    }

    @ViewBuilder
    private var titleRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            titleText
            timestampText
        } else {
            HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8) {
                titleText
                    .frame(maxWidth: .infinity, alignment: .leading)
                timestampText
                    .fixedSize()
            }
        }
    }

    private var titleText: some View {
        title
            .font(PaeoniaTypography.bodyEmphasis)
            .foregroundStyle(.paeoniaTextPrimary)
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
    }

    private var timestampText: some View {
        Text(verbatim: timestamp)
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.paeoniaTextSecondary)
            // Unread shows only as the bold preview, so VoiceOver hears it in words here.
            .accessibilityLabel(Text(verbatim: conversation.isUnread
                ? "\(String(localized: .dailyChatCardUnreadTitle(people.partnerName))). \(timestamp)"
                : timestamp))
    }

    private var timestamp: String {
        ChatRowTimestamp.text(for: max(conversation.startedAt, conversation.summary.lastMessageAt ?? .distantPast))
    }

    /// The memory's title or the story's caption, else what it is and when.
    private var title: Text {
        if let title = header.title.trimmedNonEmpty {
            return Text(verbatim: title)
        }
        switch conversation.subject {
        case .memory:
            return Text(.questionsMemoryChatUntitled(header.detail ?? ""))
        case .story(let story):
            return Text(.questionsStoryChatUntitled(ChatRowTimestamp.text(for: story.createdAt)))
        case .game(let source):
            return Text(source.kind.name)
        }
    }

    private var accessory: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            if conversation.isUnread {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: 10, height: 10)
            }
            Image(systemName: "chevron.right")
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextTertiary)
        }
        .accessibilityHidden(true)
    }
}
