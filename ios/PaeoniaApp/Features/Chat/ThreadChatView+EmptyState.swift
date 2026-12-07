import SwiftUI

extension ThreadChatView {
    /// A game's chat and the couple's own chat start empty, so they say what goes there.
    @ViewBuilder
    var chatEmptyState: some View {
        if let emptyChat, !viewModel.isLoading,
           viewModel.messages.isEmpty, viewModel.gameReferences.isEmpty,
           !viewModel.presence.partnerIsTyping {
            ViewThatFits(in: .vertical) {
                emptyChat
                ScrollView {
                    emptyChat
                }
                .scrollBounceBehavior(.basedOnSize)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.bottom, composerHeight)
        }
    }

    private var emptyChat: (some View)? {
        switch viewModel.subject.kind {
        case .game:
            emptyChat(
                title: .gamesConversationEmptyTitle,
                message: .gamesConversationEmptyMessage,
                identifier: "game.conversation.empty"
            )
        case .couple:
            emptyChat(
                title: .dailyChatCoupleEmptyTitle,
                message: .dailyChatCoupleEmptyMessage(viewModel.participants.partnerName),
                identifier: "chat.couple.empty"
            )
        case .question, .memory, .story:
            nil
        }
    }

    private func emptyChat(
        title: LocalizedStringResource,
        message: LocalizedStringResource,
        identifier: String
    ) -> some View {
        PaeoniaEmptyStateView(
            title: title,
            message: message,
            systemImage: "bubble.left.and.bubble.right"
        )
        .padding(.vertical, PaeoniaSpacing.space20)
        .contentMargins(for: .container, edges: .horizontal)
        .accessibilityIdentifier(identifier)
    }
}
