import SwiftUI

/// A button that opens a chat with the partner, drawn the same everywhere: outline bubbles, filled
/// in green while the partner has the chat open, typing dots while they write, and a dot for a
/// message this person has not read. The game toolbars and the Us header use it.
struct PartnerChatButton: View {
    let subject: ThreadChatSubject?
    let title: LocalizedStringResource
    let identifier: String
    let action: () -> Void

    @Environment(\.threadChatContext) private var context
    @State private var presence: ThreadChatPresenceModel?

    private var hasUnreadMessage: Bool {
        guard let subject else { return false }
        return context.summaries?.isUnread(subject) == true
    }

    /// The chat's rooms say what the partner does there, and `PartnerPlace` whether they are still in
    /// it, since a room hears of a leave later.
    private var partnerIsTyping: Bool { presence?.partnerIsTyping == true && isPartnerInThisChat }
    private var partnerIsInChat: Bool {
        (presence?.partnerIsTyping == true || presence?.partnerIsInChat == true) && isPartnerInThisChat
    }

    private var isPartnerInThisChat: Bool {
        guard let subject else { return false }
        return PartnerPlace.shared.isAt(.chat(subject), roomSays: true)
    }

    var body: some View {
        // A plain button with its own drawing, because a toolbar keeps only a label's symbol name and
        // drops its effects.
        Button(action: action) {
            icon
                .foregroundStyle(partnerIsInChat ? .paeoniaPresence : .paeoniaTextPrimary)
                .paeoniaToolbarIconFrame(widestSymbol: "bubble.left.and.bubble.right") {
                    if hasUnreadMessage {
                        Circle()
                            .fill(.paeoniaAccentPrimary)
                            .frame(width: 9, height: 9)
                    }
                }
                .font(.system(size: 19, weight: .medium))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(
            Text(hasUnreadMessage ? .dailyChatCardUnreadTitle(context.participants.partnerName) : title)
        )
        .accessibilityValue(partnerStatus.map(Text.init) ?? Text(verbatim: ""))
        .accessibilityIdentifier(identifier)
        .task(id: subject) { await followPartner() }
    }

    private var icon: some View {
        Image(systemName: partnerIsTyping ? "ellipsis.bubble.fill"
            : partnerIsInChat ? "bubble.left.and.bubble.right.fill" : "bubble.left.and.bubble.right")
            .symbolEffect(
                .variableColor.iterative.dimInactiveLayers, options: .repeat(.continuous), isActive: partnerIsTyping)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityHidden(true)
            .animation(PaeoniaMotion.stateChange, value: partnerIsTyping)
            .animation(PaeoniaMotion.stateChange, value: partnerIsInChat)
    }

    private var partnerStatus: LocalizedStringResource? {
        let name = context.participants.partnerName
        if partnerIsTyping { return .dailyChatTyping(name) }
        return partnerIsInChat ? .gamesConversationPartnerInChat(name) : nil
    }

    /// Follows the partner's typing and open chat while the button is on screen.
    private func followPartner() async {
        guard let subject, let coupleID = context.coupleID, let service = context.service else { return }
        let model = ThreadChatPresenceModel(coupleID: coupleID, subject: subject, service: service)
        presence = model
        await model.observe()
    }
}
