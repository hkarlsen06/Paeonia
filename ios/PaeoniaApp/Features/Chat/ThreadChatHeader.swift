import SwiftUI

/// The card that opens a memory's or a story's chat, so the conversation has something to
/// be about. A question's chat opens with its own question row instead.
nonisolated struct ThreadChatHeader: Hashable, Sendable {
    /// What this is, such as "Memory" or "Robin's story".
    let eyebrow: String
    /// The memory's title or the story's caption. Empty when there is none.
    let title: String
    /// A date line.
    let detail: String?
    /// The memory's first photo, or the story's photo or video.
    let media: MediaReference?
    var mediaContext = MediaReadContext(.memory)
    /// A memory's notes, shown under the card from the person who wrote each, the way a
    /// question's chat opens with the answers. They are not messages: they take no reply or
    /// reaction, and they never count as unread.
    var notes: [ThreadChatNote] = []
    var gameSubject: GameChatSubject?
}

/// One partner's note on a memory, as its chat shows it.
nonisolated struct ThreadChatNote: Hashable, Sendable {
    /// The user wrote it, not the partner.
    let isOwn: Bool
    let body: String
}

/// The header as a small card. It sits in the chat list like the question does in a question's
/// chat, so it scrolls away with the conversation.
struct ThreadChatHeaderCard: View {
    let header: ThreadChatHeader
    /// Opens what the chat is about. Nil leaves the card as it is, with no tap.
    var onOpen: (() -> Void)?

    private static let photoSize: CGFloat = 64
    private static let maximumWidth: CGFloat = 360
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if let onOpen {
                Button(action: onOpen) { card }
                    .buttonStyle(.paeoniaPressableRow)
            } else {
                card
            }
        }
        .padding(.horizontal, PaeoniaSpacing.space12)
        .padding(.vertical, PaeoniaSpacing.space8)
        .frame(maxWidth: .infinity)
    }

    private var card: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            if let media = header.media {
                MemoryMediaImageView(
                    media: media.withoutDuration, context: header.mediaContext,
                    height: Self.photoSize,
                    cornerRadius: PaeoniaRadius.radius12,
                    allowsViewing: false
                )
                .frame(width: Self.photoSize)
                .accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                Text(verbatim: header.eyebrow)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaOrnament)
                if !header.title.isEmpty {
                    Text(verbatim: header.title)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextPrimary)
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let detail = header.detail {
                    Text(verbatim: detail)
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(PaeoniaSpacing.space12)
        .frame(maxWidth: Self.maximumWidth)
        .background(
            RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)
                .fill(.paeoniaSurfaceSecondary)
        )
        .contentShape(.rect(cornerRadius: PaeoniaRadius.radius16))
        .accessibilityElement(children: .combine)
    }
}
