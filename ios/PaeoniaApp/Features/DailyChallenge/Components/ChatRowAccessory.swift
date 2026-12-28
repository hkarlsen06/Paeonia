import SwiftUI

/// The icon for where the chat's newest message or answer stands, at the end of a chat card.
/// Arrows are the user's own and bubbles the partner's, filled until someone opens them.
/// After a call it is a phone, with an arrow out when the user called and in when the partner did.
/// Something new that is not the newest, such as a message under the user's own answer, shows a dot.
struct ChatRowAccessory: View {
    let isUnread: Bool
    let status: ThreadChatStatus?

    var body: some View {
        Group {
            if isUnread, status?.isNew != true {
                Circle()
                    .fill(.paeoniaAccentPrimary)
                    .frame(width: 10, height: 10)
            } else if let status {
                Image(systemName: status.systemImage)
                    .accessibilityHidden(true)
                    .font(PaeoniaTypography.body.weight(.medium))
                    .foregroundStyle(status.isNew ? Color.paeoniaAccentPrimary : Color.paeoniaTextSecondary)
                    .contentTransition(.symbolEffect(.replace))
                    .rotationEffect(status.rotation)
                    .animation(PaeoniaMotion.stateChange, value: status)
            }
        }
        .accessibilityHidden(true)
    }
}

extension ThreadChatStatus {
    /// The partner's, and the user has not seen it.
    fileprivate var isNew: Bool { self == .received || self == .missedCall }

    fileprivate var systemImage: String {
        switch self {
        case .sent: "location.north.fill"
        case .opened: "location.north"
        case .received: "bubble.left.fill"
        case .read: "bubble.left"
        case .outgoingCall: "phone.arrow.up.right"
        case .incomingCall: "phone.arrow.down.left"
        case .missedCall: "phone.arrow.down.left.fill"
        }
    }

    /// The arrow is the compass needle on its side, a paper plane that flies off to the right.
    fileprivate var rotation: Angle {
        switch self {
        case .sent, .opened: .degrees(90)
        case .received, .read, .outgoingCall, .incomingCall, .missedCall: .zero
        }
    }

    /// What VoiceOver adds after the user's own message, and who called. The cards already say when
    /// the partner's message is new.
    nonisolated func spoken(partnerName: String) -> String? {
        switch self {
        case .sent: String(localized: .chatsStatusSent)
        case .opened: String(localized: .chatsStatusOpened)
        case .received, .read: nil
        case .outgoingCall: String(localized: .chatsStatusYouCalled)
        case .incomingCall, .missedCall: String(localized: .chatsStatusPartnerCalled(partnerName))
        }
    }
}
