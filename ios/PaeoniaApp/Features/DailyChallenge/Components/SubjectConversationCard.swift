import SwiftUI

/// A row for the chat about a memory, a story or a game, in the same list as the question
/// rows: the photo, what it is ("Memory", "Robin's story", "Game · Dots and Boxes"), a
/// memory's title, and the newest message. Tapping it opens the chat.
struct SubjectConversationCard: View {
    let conversation: SubjectConversation
    let people: StoryPeople
    let onOpen: () -> Void

    /// The question rows' avatar column has the same width, so the text of every row lines up.
    static let photoSize: CGFloat = 56

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var header: ThreadChatHeader { conversation.header(people: people) }

    var body: some View {
        Button(action: onOpen) { card }
            .buttonStyle(.paeoniaPressableRow)
            .accessibilityIdentifier("chat.conversation.\(conversation.id.uuidString.lowercased())")
    }

    private var card: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space12))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        return PaeoniaCard(surface: conversation.isUnread ? .attention : .tile) {
            layout {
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
                media: media.withoutDuration, context: header.mediaContext,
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

    /// What it is and the date on the first line, a memory's title under them, then the newest
    /// message with the chevron. A story's or a game's card has no title line: a story's would
    /// repeat the label and the date, and a game's name joins the label.
    private var labels: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            eyebrowRow
            if let memoryTitle {
                memoryTitle
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            }
            HStack(alignment: .lastTextBaseline, spacing: PaeoniaSpacing.space12) {
                if let preview = conversation.summary.lastMessagePreview {
                    let isOwn = conversation.summary.lastMessageSenderUserID == people.currentUserID
                    let name = isOwn ? String(localized: .chatsCoupleChatYou) : people.partnerName
                    AuthorLine(
                        people.author(isCurrentUser: isOwn), Text(verbatim: preview),
                        spoken: String(localized: .chatsCoupleChatPreview(name, preview))
                    )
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
    private var eyebrowRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            eyebrowText
            timestampText
        } else {
            HStack(alignment: .firstTextBaseline, spacing: PaeoniaSpacing.space8) {
                eyebrowText
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                timestampText
                    .fixedSize()
            }
        }
    }

    /// "Memory", "Robin's story", or "Game · " and the game's name.
    private var eyebrowText: some View {
        let eyebrow = switch conversation.subject {
        case .game(let source): "\(header.eyebrow) · \(String(localized: source.kind.name))"
        case .memory, .story: header.eyebrow
        }
        return Text(verbatim: eyebrow)
            .font(PaeoniaTypography.caption.weight(.semibold))
            .foregroundStyle(.paeoniaOrnament)
    }

    private var timestampText: some View {
        Text(verbatim: timestamp)
            .font(PaeoniaTypography.caption)
            .monospacedDigit()
            .foregroundStyle(.paeoniaTextSecondary)
            // Unread shows only as the bold preview, so VoiceOver hears it in words here.
            .accessibilityLabel(Text(verbatim: conversation.isUnread
                ? "\(String(localized: .dailyChatCardUnreadTitle(people.partnerName))). \(timestamp)"
                : timestamp))
    }

    private var timestamp: String {
        ChatRowTimestamp.text(for: max(conversation.startedAt, conversation.summary.lastMessageAt ?? .distantPast))
    }

    /// The memory's title, else its date.
    private var memoryTitle: Text? {
        guard case .memory = conversation.subject else { return nil }
        if let title = header.title.trimmedNonEmpty {
            return Text(verbatim: title)
        }
        return Text(.questionsMemoryChatUntitled(header.detail ?? ""))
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
