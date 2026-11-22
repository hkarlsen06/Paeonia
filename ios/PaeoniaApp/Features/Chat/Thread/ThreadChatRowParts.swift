import ExyteChat
import SwiftUI

/// The union of a row's swipeable payload frames, so your own rows know where the
/// empty space left of the bubble ends.
struct ThreadChatPayloadFrameKey: PreferenceKey {
    static let defaultValue: CGRect = .zero

    static func reduce(value: inout CGRect, nextValue: () -> CGRect) {
        let next = nextValue()
        guard !next.isEmpty else { return }
        value = value.isEmpty ? next : value.union(next)
    }
}

enum ThreadChatBubbleMetrics {
    static let horizontalInset: CGFloat = 14
    static let verticalInset: CGFloat = 10
}

/// Rounded bubbles whose corners tighten where they join the next or previous
/// message from the same person.
enum ThreadChatBubbleShape {
    private static let radius = PaeoniaRadius.radius20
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
        .foregroundStyle(isCurrentUser ? Color.paeoniaTextPrimary.opacity(0.72) : Color.paeoniaAccentPrimary)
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
            .background(
                .paeoniaSurfaceSecondary.opacity(0.72),
                in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)
            )
        }
        .buttonStyle(.plain)
        .frame(maxWidth: maxWidth, alignment: isCurrentUser ? .trailing : .leading)
        .accessibilityHint(Text(.dailyChatReplyJumpHint))
    }
}

/// Who wrote the quoted message and what it said, or the call a reply answers.
struct ThreadChatReplyPreviewContent: View {
    let preview: ThreadChatReplyPreview
    let snippetLineLimit: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let call = preview.call {
                // One line, as the call's own row reads: icon, title and time.
                HStack(spacing: PaeoniaSpacing.space4) {
                    Image(systemName: call.symbol)
                        .accessibilityHidden(true)
                    Text(verbatim: call.title)
                        .foregroundStyle(.paeoniaAccentPrimary)
                    Text(verbatim: "·")
                        .accessibilityHidden(true)
                    Text(call.time, format: .dateTime.hour().minute())
                }
                .font(PaeoniaTypography.caption.weight(.semibold))
                .foregroundStyle(.paeoniaTextSecondary)
                .lineLimit(1)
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

    @ViewBuilder
    private var snippet: some View {
        if let first = preview.attachments.first {
            HStack(alignment: .top, spacing: PaeoniaSpacing.space8) {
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
                .fixedSize()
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

extension View {
    @ViewBuilder
    func frameGetterIfNeeded(_ frame: Binding<CGRect>?) -> some View {
        if let frame {
            frameGetter(frame)
        } else {
            self
        }
    }
}

/// Three dots that rise and fade in turn while the partner types. They hold still
/// under Reduce Motion. Tidex's timing: 0.5 seconds a beat, 0.15 seconds apart.
struct ThreadChatTypingDots: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var isRaised = [false, false, false]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(0..<3, id: \.self) { index in
                Circle()
                    .fill(.paeoniaTextTertiary)
                    .frame(width: 7, height: 7)
                    .scaleEffect(reduceMotion || isRaised[index] ? 1 : 0.5)
                    .opacity(reduceMotion || isRaised[index] ? 1 : 0.4)
            }
        }
        .padding(.vertical, PaeoniaSpacing.space4)
        .onAppear {
            guard !reduceMotion else { return }
            for index in 0..<3 {
                withAnimation(
                    PaeoniaMotion.standardCurve(duration: 0.5)
                        .repeatForever(autoreverses: true)
                        .delay(Double(index) * 0.15)
                ) {
                    isRaised[index] = true
                }
            }
        }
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
        .opacity(isShown ? 1 : 0)
        .accessibilityHidden(!isShown)
        .task {
            guard !isShown else { return }
            try? await Task.sleep(for: .seconds(Self.delay - Date.now.timeIntervalSince(writtenAt)))
            isShown = true
        }
    }
}
