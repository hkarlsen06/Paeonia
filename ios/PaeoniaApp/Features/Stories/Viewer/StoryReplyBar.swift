import SwiftUI

/// The message field under the partner's story. A tap pulls the story's chat up with its
/// composer ready, so the reply is written where the conversation is. A dot says the other
/// person wrote something the user has not read.
struct StoryReplyBar: View {
    let partnerName: String
    let hasUnreadReply: Bool
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: PaeoniaSpacing.space8) {
                Text(.storiesViewerReplyPlaceholder(partnerName))
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.white.opacity(0.7))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hasUnreadReply {
                    Circle()
                        .fill(.paeoniaAccentPrimary)
                        .frame(width: 10, height: 10)
                }
            }
            .padding(.horizontal, PaeoniaSpacing.space16)
            .frame(minHeight: 44)
            .contentShape(Capsule())
            .glassEffect(.regular, in: Capsule())
        }
        .buttonStyle(.plain)
        .disabled(!isEnabled)
        .accessibilityValue(hasUnreadReply ? Text(.storiesViewerRepliesUnread) : Text(verbatim: ""))
    }
}

/// Opens the replies to a story. A dot says the other person wrote one the user has not read.
struct StoryRepliesButton: View {
    let isUnread: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: 40))
        .overlay(alignment: .topTrailing) {
            if isUnread {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(.black.opacity(0.4), lineWidth: 1.5))
                    .padding(PaeoniaSpacing.space2)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityLabel(Text(.storiesViewerRepliesOpenAccessibility))
        .accessibilityValue(isUnread ? Text(.storiesViewerRepliesUnread) : Text(verbatim: ""))
    }
}
