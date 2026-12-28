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

/// The quoted message after its sender's avatar, an answer under its title, or the call a reply
/// answers.
struct ThreadChatReplyPreviewContent: View {
    let preview: ThreadChatReplyPreview
    let snippetLineLimit: Int
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let call = preview.call {
                callQuote(call)
            } else {
                if preview.author == nil {
                    Text(verbatim: preview.senderName)
                        .font(PaeoniaTypography.caption.weight(.semibold))
                        .foregroundStyle(.paeoniaAccentPrimary)
                }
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
        if preview.attachments.isEmpty {
            line
        } else {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space4))
                : AnyLayout(HStackLayout(alignment: .top, spacing: PaeoniaSpacing.space8))
            layout {
                ThreadChatAttachmentThumbnails(attachments: preview.attachments)
                line
                    // VoiceOver says who wrote it before it describes the pictures.
                    .accessibilitySortPriority(1)
            }
        }
    }

    /// The quoted words. A message starts with its sender's avatar, and an answer has its title above.
    @ViewBuilder
    private var line: some View {
        if let author = preview.author {
            AuthorLine(
                author, isVoiceLine ? Text("\(Self.waveform) \(words ?? "")") : Text(verbatim: words ?? ""),
                spoken: [preview.senderName, words].compactMap(\.self).joined(separator: ", "), textStyle: .caption1
            )
        } else if isVoiceLine {
            Label {
                Text(verbatim: words ?? "")
            } icon: {
                Self.waveform
            }
        } else if let words {
            Text(verbatim: words)
        }
    }

    // The words beside it say that it is a voice message.
    // swiftlint:disable:next accessibility_label_for_image
    private static let waveform = Image(systemName: "waveform")

    private var isVoiceLine: Bool { preview.isVoice && preview.attachments.isEmpty }

    private var words: String? {
        if let first = preview.attachments.first {
            // The thumbnails alone don't show that it moves or plays.
            return preview.snippet?.trimmedNonEmpty
                ?? (first.kind == .photo ? nil : String(localized: first.previewLabel))
        }
        if preview.isVoice { return String(localized: .dailyChatVoicePreview) }
        if preview.isDeleted { return String(localized: .dailyChatReplyDeleted) }
        if let snippet = preview.snippet { return snippet }
        return String(localized: preview.isAnswer ? .dailyChatReplyAnswerUnavailable : .dailyChatReplyUnavailable)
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
        // It stands alone, so it starts with a capital in every language, like "Yesterday".
        let day = Date.FormatStyle(capitalizationContext: .beginningOfSentence).weekday(.wide).day().month(.wide)
        return date.formatted(calendar.isDate(date, equalTo: .now, toGranularity: .year) ? day : day.year())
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
