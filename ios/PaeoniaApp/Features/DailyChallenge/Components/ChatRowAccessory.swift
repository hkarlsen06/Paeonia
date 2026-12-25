import SwiftUI

/// The dot for something unread and the chevron at the end of a chat card.
struct ChatRowAccessory: View {
    let isUnread: Bool
    var showsChevron = true

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            if isUnread {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: 10, height: 10)
            }
            if showsChevron {
                Image(systemName: "chevron.right")
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
            }
        }
        .accessibilityHidden(true)
    }
}
