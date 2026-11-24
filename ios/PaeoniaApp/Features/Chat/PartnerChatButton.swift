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

    private var partnerIsTyping: Bool { presence?.partnerIsTyping == true }
    private var partnerIsInChat: Bool { partnerIsTyping || presence?.partnerIsInChat == true }

    var body: some View {
        // A plain button with its own drawing, because a toolbar keeps only a label's symbol name and
        // drops its effects. The fixed frame keeps what sits beside it still when the state changes.
        Button(action: action) {
            icon
                .font(.system(size: 19, weight: .medium))
                .foregroundStyle(partnerIsInChat ? .paeoniaPresence : .paeoniaTextPrimary)
                .frame(width: PaeoniaSpacing.compactButtonHeight, height: PaeoniaSpacing.compactButtonHeight)
                .overlay(alignment: .topTrailing) {
                    if hasUnreadMessage {
                        Circle()
                            .fill(.paeoniaAccentPrimary)
                            .frame(width: 9, height: 9)
                            .padding(PaeoniaSpacing.space4)
                    }
                }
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
