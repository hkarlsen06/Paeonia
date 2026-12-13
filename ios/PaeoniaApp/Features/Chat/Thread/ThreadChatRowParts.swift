import SwiftUI

/// The left edge of the widest swipeable part of a message.
struct ThreadChatPayloadLeadingKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        guard let next = nextValue() else { return }
        value = min(value ?? next, next)
    }
}

enum ThreadChatBubbleMetrics {
    static let horizontalInset: CGFloat = 14
    static let verticalInset: CGFloat = 10

    /// Keep the two sides distinct while leaving room for secondary text.
    static let outgoing = Color.paeoniaOutgoingMessage.mix(with: .paeoniaAccentPressed, by: 0.22)
    static let incoming = Color.paeoniaSurfaceSecondary.mix(with: .paeoniaBackdropGlow, by: 0.11)
}

/// Rounded bubbles whose corners tighten where they join the next or previous
/// message from the same person.
enum ThreadChatBubbleShape {
    /// The corner of a bubble that joins nothing. A zoom source can clip only to a plain rounded
    /// rectangle, so it rounds all four corners to this one.
    static let radius = PaeoniaRadius.radius20
    private static let joinedRadius: CGFloat = 6

    static func shape(for context: ThreadChatGroupContext) -> UnevenRoundedRectangle {
        UnevenRoundedRectangle(
            cornerRadii: RectangleCornerRadii(
                topLeading: !context.isCurrentUser && context.joinsPrevious ? joinedRadius : radius,
                bottomLeading: !context.isCurrentUser && context.joinsNext ? joinedRadius : radius,
                bottomTrailing: context.isCurrentUser && context.joinsNext ? joinedRadius : radius,
                topTrailing: context.isCurrentUser && context.joinsPrevious ? joinedRadius : radius
            ),
            style: .continuous
        )
    }
}

/// The line above an answer: whose answer it is, and a small star when this person starred it.
/// Only this person sees their stars, so the star never shows on the partner's phone.
struct ThreadChatAnswerHeader: View {
    let answerID: UUID
    let isCurrentUser: Bool
    let partnerName: String

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            Label {
                Text(isCurrentUser ? .dailyChallengeYourAnswerTitle : .dailyChatAnswerPartnerTitle(partnerName))
            } icon: {
                Image(systemName: "quote.opening")
            }
            if FavoritesStore.shared.isFavorite(.answer(answerID)) {
                Image(systemName: "star.fill")
                    .accessibilityLabel(Text(.favoritesStarred))
            }
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(isCurrentUser ? Color.paeoniaTextSecondary : Color.paeoniaPartnerText)
    }
}

/// The message a reply answers, shown small above the reply. Tapping it jumps there.
struct ThreadChatQuotedMessage: View {
    let preview: ThreadChatReplyPreview
    let isCurrentUser: Bool
    let maxWidth: CGFloat
    let onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            HStack(alignment: .top, spacing: PaeoniaSpacing.space8) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: 3)
                ThreadChatReplyPreviewContent(preview: preview, snippetLineLimit: 2)
            }
            .padding(.horizontal, PaeoniaSpacing.space8)
            .padding(.vertical, PaeoniaSpacing.space4 + 2)
            .fixedSize(horizontal: false, vertical: true)
            .background {
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)
                    .fill(.paeoniaSurfaceSecondary)
                    .strokeBorder(.paeoniaBorder, lineWidth: PaeoniaRadius.strokeDefault)
            }
        }
        .buttonStyle(.paeoniaPressableRow)
        .frame(maxWidth: maxWidth, alignment: isCurrentUser ? .trailing : .leading)
        .accessibilityHint(Text(.dailyChatReplyJumpHint))
    }
}

/// Who wrote the quoted message and what it said, or the call a reply answers.
struct ThreadChatReplyPreviewContent: View {
    let preview: ThreadChatReplyPreview
    let snippetLineLimit: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let call = preview.call {
                callQuote(call)
            } else {
                Text(verbatim: preview.senderName)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaAccentPrimary)
                snippet
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .lineLimit(snippetLineLimit)
                    .multilineTextAlignment(.leading)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func callQuote(_ call: ThreadChatReplyPreview.CallQuote) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space2))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space4))
        return layout {
            Label {
                Text(verbatim: call.title)
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: call.symbol)
                    .accessibilityHidden(true)
            }
            if !dynamicTypeSize.isAccessibilitySize {
                Text(verbatim: "·")
                    .accessibilityHidden(true)
            }
            Text(call.time, format: .dateTime.hour().minute())
                .monospacedDigit()
                .fixedSize()
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(.paeoniaTextSecondary)
    }

    @ViewBuilder
    private var snippet: some View {
        if let first = preview.attachments.first {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space4))
                : AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space8))
            layout {
                ThreadChatAttachmentThumbnails(attachments: preview.attachments)
                if let text = preview.snippet?.trimmedNonEmpty {
                    Text(verbatim: text)
                } else if first.kind != .photo {
                    // The thumbnails alone don't show that it moves or plays.
                    Text(first.previewLabel)
                }
            }
        } else if preview.isVoice {
            Label {
                Text(.dailyChatVoicePreview)
            } icon: {
                Image(systemName: "waveform")
            }
        } else if preview.isDeleted {
            Text(.dailyChatReplyDeleted)
        } else if let text = preview.snippet {
            Text(verbatim: text)
        } else if preview.isAnswer {
            Text(.dailyChatReplyAnswerUnavailable)
        } else {
            Text(.dailyChatReplyUnavailable)
        }
    }
}

/// The day between groups of messages, like Tidex's separator.
struct ThreadChatDateSeparator: View {
    let date: Date

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            rule
            Text(label)
                .font(.caption2)
                .foregroundStyle(.paeoniaTextTertiary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .layoutPriority(1)
                .accessibilityAddTraits(.isHeader)
            rule
        }
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space8)
    }

    private var rule: some View {
        Rectangle()
            .fill(.paeoniaBorder)
            .frame(height: 1)
            .accessibilityHidden(true)
    }

    private var label: String {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return String(localized: .dailyChatDateToday) }
        if calendar.isDateInYesterday(date) { return String(localized: .dailyChatDateYesterday) }
        if calendar.isDate(date, equalTo: .now, toGranularity: .year) {
            return date.formatted(.dateTime.weekday(.wide).day().month(.wide))
        }
        return date.formatted(.dateTime.weekday(.wide).day().month(.wide).year())
    }
}

extension DailyChallengeParticipants {
    /// Who is who, for the words that say who reacted.
    var reactionParticipants: ReactionParticipants {
        ReactionParticipants(currentUserID: currentUserID, partnerName: partnerName)
    }
}

/// Most messages reach the server within a second, so Sending shows only for one that has
/// waited longer. Until then it keeps its space, and the line under the bubble doesn't jump.
/// It counts from when the message was written, because a redraw of the list makes this view anew.
struct ThreadChatSendingStatus: View {
    private static let delay: TimeInterval = 1

    let writtenAt: Date
    @State private var isShown: Bool

    init(writtenAt: Date) {
        self.writtenAt = writtenAt
        _isShown = State(initialValue: Date.now.timeIntervalSince(writtenAt) >= Self.delay)
    }

    var body: some View {
        HStack(spacing: 3) {
            ProgressView().controlSize(.mini)
            Text(.dailyChatStatusSending)
        }
        .animation(PaeoniaMotion.buttonPress) { $0.opacity(isShown ? 1 : 0) }
        .accessibilityHidden(!isShown)
        .task {
            guard !isShown else { return }
            try? await Task.sleep(for: .seconds(Self.delay - Date.now.timeIntervalSince(writtenAt)))
            guard !Task.isCancelled else { return }
            isShown = true
        }
    }
}
