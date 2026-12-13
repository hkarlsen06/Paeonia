import SwiftUI

/// What stays in the chat where a message was before its sender took it back. It sits on the
/// sender's side as a quiet outline, with no text, photo, voice message or reactions.
struct ThreadChatDeletedNote: View {
    let isPending: Bool
    let wasRefused: Bool
    let isCurrentUser: Bool
    let partnerName: String
    let shape: UnevenRoundedRectangle

    private var note: LocalizedStringResource {
        if wasRefused { return .dailyChatErrorDeleteTitle }
        if isPending { return .dailyChatDeletedPending }
        return isCurrentUser ? .dailyChatDeletedYou : .dailyChatDeletedPartner(partnerName)
    }

    var body: some View {
        Text(note)
            .font(PaeoniaTypography.caption.italic())
            .foregroundStyle(wasRefused ? Color.paeoniaErrorText : .paeoniaTextTertiary)
            .padding(.horizontal, ThreadChatBubbleMetrics.horizontalInset)
            .padding(.vertical, PaeoniaSpacing.space8)
            .overlay { shape.strokeBorder(Color.paeoniaTextTertiary.paeoniaShade(.medium), lineWidth: 1) }
            .accessibilityLabel(Text(note))
            .accessibilityIdentifier("chat.message.deletionStatus")
    }
}
