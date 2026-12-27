import SwiftUI

/// The message field under the partner's story. A tap pulls the story's chat up with its
/// composer ready, so the reply is written where the conversation is. A dot says the other
/// person wrote something the user has not read.
struct StoryReplyBar: View {
    let partnerName: String
    let hasUnreadReply: Bool
    let isEnabled: Bool
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: PaeoniaSpacing.compactButtonHeight / 2, style: .continuous)
        let prompt = LocalizedStringResource.storiesViewerReplyPlaceholder(partnerName)
        Button(action: action) {
            HStack(spacing: PaeoniaSpacing.space8) {
                Text(dynamicTypeSize.isAccessibilitySize ? .dailyChatActionReply : prompt)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if hasUnreadReply {
                    Circle()
                        .fill(.paeoniaAccentPrimary)
                        .frame(width: 10, height: 10)
                }
            }
            .padding(.horizontal, PaeoniaSpacing.space16)
            .padding(.vertical, PaeoniaSpacing.space8)
            .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
            .contentShape(shape)
            .paeoniaGlassEffect(.regular, in: shape)
        }
        .buttonStyle(.paeoniaPressableRow)
        .opacity(isEnabled ? 1 : 0.65)
        .disabled(!isEnabled)
        .accessibilityLabel(Text(prompt))
        .accessibilityValue(hasUnreadReply ? Text(.storiesViewerRepliesUnread) : Text(verbatim: ""))
    }
}

/// Opens the chat about your own story, also before anyone has written in it. A dot says the
/// other person wrote something the user has not read.
struct StoryRepliesButton: View {
    let partnerName: String
    let hasConversation: Bool
    let isUnread: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 17, weight: .semibold))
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
        .accessibilityLabel(Text(
            hasConversation ? .storiesViewerRepliesOpenAccessibility : .storiesViewerReplyPlaceholder(partnerName)
        ))
        .accessibilityValue(isUnread ? Text(.storiesViewerRepliesUnread) : Text(verbatim: ""))
    }
}
