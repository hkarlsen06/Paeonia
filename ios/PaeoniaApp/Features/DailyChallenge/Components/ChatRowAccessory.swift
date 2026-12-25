import SwiftUI

/// The icon for where the chat's newest message stands and the chevron at the end of a chat card.
/// Arrows are the user's own messages and bubbles the partner's, filled until someone opens them.
/// Something new that is not the newest message, such as an answer or a missed call, shows a dot.
struct ChatRowAccessory: View {
    let isUnread: Bool
    let status: ThreadChatStatus?
    var showsChevron = true

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            if isUnread, status != .received {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: 10, height: 10)
            } else if let status {
                Image(systemName: status.systemImage)
                    .accessibilityHidden(true)
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(status == .received ? Color.paeoniaAccentPrimary : Color.paeoniaTextSecondary)
                    .contentTransition(.symbolEffect(.replace))
                    .rotationEffect(status.rotation)
                    .animation(PaeoniaMotion.stateChange, value: status)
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

extension ThreadChatStatus {
    fileprivate var systemImage: String {
        switch self {
        case .sent: "location.north.fill"
        case .opened: "location.north"
        case .received: "bubble.left.fill"
        case .read: "bubble.left"
        }
    }

    /// The arrow is the compass needle on its side, a paper plane that flies off to the right.
    fileprivate var rotation: Angle {
        switch self {
        case .sent, .opened: .degrees(90)
        case .received, .read: .zero
        }
    }

    /// What VoiceOver adds after the user's own message. The cards already say when the partner's is new.
    nonisolated var spoken: String? {
        switch self {
        case .sent: String(localized: .chatsStatusSent)
        case .opened: String(localized: .chatsStatusOpened)
        case .received, .read: nil
        }
    }
}
