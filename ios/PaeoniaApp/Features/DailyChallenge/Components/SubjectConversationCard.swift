import SwiftUI

/// A row for the chat about a memory or a story, in the same list as the question rows:
/// the photo, what it is ("Memory", "Robin's story"), its title or caption, and the newest
/// message. Tapping it opens the chat.
struct SubjectConversationCard: View {
    let conversation: SubjectConversation
    let people: StoryPeople
    let onOpen: () -> Void

    private static let photoSize: CGFloat = 56

    private var header: ThreadChatHeader { conversation.header(people: people) }

    var body: some View {
        Button(action: onOpen) { card }
            .buttonStyle(.plain)
            .accessibilityIdentifier("chat.conversation.\(conversation.id.uuidString.lowercased())")
            .overlay {
                if conversation.isUnread {
                    RoundedRectangle(cornerRadius: PaeoniaRadius.standard, style: .continuous)
                        .strokeBorder(.paeoniaAccentPrimary, lineWidth: PaeoniaRadius.strokeEmphasis)
                }
            }
    }

    private var card: some View {
        PaeoniaCard {
            HStack(spacing: PaeoniaSpacing.space12) {
                thumbnail
                    .frame(width: Self.photoSize, height: Self.photoSize)
                    .accessibilityHidden(true)

                labels
                    .frame(maxWidth: .infinity, alignment: .leading)

                accessory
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

    private var labels: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(verbatim: header.eyebrow)
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaAccentPrimary)
            title
                .font(PaeoniaTypography.bodyEmphasis)
                .foregroundStyle(.paeoniaTextPrimary)
                .lineLimit(2)
            Text(verbatim: timestamp)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(.paeoniaTextSecondary)
                // Unread shows only as the bold preview, so VoiceOver hears it in words here.
                .accessibilityLabel(Text(verbatim: conversation.isUnread
                    ? "\(String(localized: .dailyChatCardUnreadTitle(people.partnerName))). \(timestamp)"
                    : timestamp))
            if let preview = conversation.summary.lastMessagePreview {
                let name = conversation.summary.lastMessageSenderUserID == people.currentUserID
                    ? String(localized: .chatsCoupleChatYou) : people.partnerName
                Text(.chatsCoupleChatPreview(name, preview))
                    .font(conversation.isUnread ? PaeoniaTypography.bodyEmphasis : PaeoniaTypography.caption)
                    .foregroundStyle(conversation.isUnread ? Color.paeoniaTextPrimary : Color.paeoniaTextSecondary)
                    .lineLimit(2)
            }
        }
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
