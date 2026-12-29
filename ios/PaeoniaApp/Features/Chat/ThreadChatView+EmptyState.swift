import SwiftUI

extension ThreadChatView {
    /// A game's chat and the couple's own chat start empty, so they say what goes there.
    @ViewBuilder
    var chatEmptyState: some View {
        if let emptyChat, viewModel.messages.isEmpty, viewModel.gameReferences.isEmpty,
           !viewModel.presence.partnerIsTyping {
            PaeoniaFittingScroll {
                if viewModel.isLoading {
                    ProgressView(.dailyChatLoadingMessages)
                        .accessibilityIdentifier("chat.history.loading")
                } else if let failure = viewModel.historyLoadFailure {
                    PaeoniaLoadFailureView(
                        failure: failure, offlineTitle: .dailyChatErrorLoadTitle, offlineMessage: .commonOfflineMessage
                    ) { retryHistory }
                } else if !viewModel.hasPendingDeleteWithoutRow {
                    emptyChat
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            // Outside the scroll view, which would otherwise measure its height with wider lines than it draws.
            .contentMargins(for: .container, edges: .horizontal)
            .padding(.bottom, composerHeight)
        }
    }

    /// Keep Retry within reach after someone writes the first local message.
    @ViewBuilder
    var historyRetry: some View {
        if viewModel.historyLoadFailure != nil,
           !viewModel.messages.isEmpty || viewModel.presence.partnerIsTyping {
            HStack {
                Text(.dailyChatErrorLoadTitle)
                    .font(PaeoniaTypography.caption)
                retryHistory
            }
            .padding(.horizontal, PaeoniaSpacing.space12)
            .frame(maxWidth: .infinity)
            .background(.paeoniaBackgroundPrimary)
        }
    }

    private var retryHistory: some View {
        Button(.commonTryAgain) {
            Task { await viewModel.load() }
        }
        .buttonStyle(PaeoniaQuietButtonStyle(isLoading: viewModel.isLoading))
        .disabled(viewModel.isLoading)
        .accessibilityIdentifier("chat.history.retry")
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
        .accessibilityIdentifier(identifier)
    }
}
