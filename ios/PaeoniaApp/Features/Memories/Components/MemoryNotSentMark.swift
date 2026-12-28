import SwiftUI

/// Under a memory with something the server refused, in the words a chat message has then
/// (`ThreadChatMessageRow`). A memory that only waits, such as for a connection, shows nothing.
struct MemoryNotSentMark: View {
    let sendAgain: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        layout {
            HStack(spacing: PaeoniaSpacing.space4) {
                Image(systemName: "exclamationmark.circle.fill")
                    .accessibilityHidden(true)
                Text(.dailyChatStatusFailed)
            }
            .font(PaeoniaTypography.caption.weight(.medium))
            .foregroundStyle(.paeoniaErrorText)

            Button(action: sendAgain) {
                Text(.commonTryAgain)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaAccentPrimary)
                    .frame(minHeight: PaeoniaSpacing.compactButtonHeight)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableRow)
            // The mark takes the room of its text, and the button still reaches 44 points.
            .padding(.vertical, dynamicTypeSize.isAccessibilitySize ? 0 : -PaeoniaSpacing.space12)
            .accessibilityIdentifier("memory.sendAgain")
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
