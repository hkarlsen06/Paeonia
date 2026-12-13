import SwiftUI

// MARK: - Long-press menu

extension ThreadChatView {
    /// The star in the toolbar. Only a question's page has one: the question is the favorite.
    var questionFavorite: FavoriteTarget? {
        viewModel.subject.kind == .question ? .question(viewModel.subject.id) : nil
    }

    /// What the long-press menu offers on a row, or nil when it offers nothing, so the
    /// row opens no menu.
    func menuContent(for row: ThreadChatRow?) -> ThreadChatMenuContent? {
        guard let row else { return nil }
        let actions = ThreadChatMenuAction.items(for: row)
        let reactions = reactableItem(row).map { item in
            ThreadChatMenuContent.Reactions(
                emojis: ReactionPalette.shared.emojis, current: viewModel.ownReaction(to: item)
            )
        }
        guard !actions.isEmpty || reactions != nil else { return nil }
        return ThreadChatMenuContent(
            side: row.isCurrentUser ? .trailing : .leading,
            createdAt: row.createdAt,
            actions: actions,
            reactions: reactions
        )
    }

    /// A row's tap, which does nothing while the long-press menu is open. The finger that
    /// opened the menu still rests on the row, and on a device lifting it ends the row's tap
    /// too, which would open a photo behind the menu. Views a row shows that act on their own
    /// check `threadChatMenu`.
    func rowTap(_ action: @escaping () -> Void) -> () -> Void {
        { if !menu.isPresented { action() } }
    }

    func rowTap<Value>(_ action: @escaping (Value) -> Void) -> (Value) -> Void {
        { value in if !menu.isPresented { action(value) } }
    }

    func openMenu(_ source: ThreadChatMenuSource) {
        guard let content = menuContent(for: projection.rowsByID[source.rowID]) else { return }
        PaeoniaKeyboard.dismiss()
        let rowID = source.rowID
        menu.present(
            source, content: content, partnerAvatar: avatarStyling?.decorations.partner ?? .none,
            onAction: { handleMenuAction($0, onRow: rowID) },
            onReact: { emoji in
                if let item = reactableItem(projection.rowsByID[rowID]) { react(emoji, to: item) }
            }
        )
    }

    // swiftlint:disable:next cyclomatic_complexity
    private func handleMenuAction(_ action: ThreadChatMenuAction, onRow rowID: String) {
        guard let row = projection.rowsByID[rowID] else { return }
        switch action {
        case .reply:
            if let target = row.message {
                viewModel.setReplyTarget(target)
            } else if let answer = row.answer {
                viewModel.setReplyTarget(answer)
            }
        case .edit:
            if let target = row.message { viewModel.startEditing(target) }
        case .copy:
            UIPasteboard.general.string = row.copyText
        case .delete:
            if let target = row.message { viewModel.askToDelete(target) }
        case .report:
            report(row)
        case .saveToChat:
            if let target = row.message { Task { await viewModel.act(.save, on: target) } }
        case .favorite, .unfavorite:
            // Only this person sees the star.
            if let answer = row.answer { Task { await FavoritesStore.shared.toggle(.answer(answer.answerID)) } }
        }
    }

    private func report(_ row: ThreadChatRow) {
        switch row.kind {
        case let .answer(answer, _):
            onReport?(.dailyAnswer(answerID: answer.answerID, sentAt: answer.answeredAt, hasMedia: answer.hasMedia))
        case let .message(target):
            onReport?(.threadMessage(
                messageID: target.id,
                sentAt: target.createdAt,
                hasMedia: target.hasMedia
            ))
        case .question, .partnerChoiceMatch, .waiting, .subjectHeader, .note, .typing, .pendingAnswer, .gameResult,
             .gameResultRun:
            break
        }
    }
}

extension EnvironmentValues {
    /// The chat's long-press menu, for the rows it shows. A view a row shows that acts on its
    /// own, such as a photo answer, does nothing while the menu is open (`ThreadChatView.rowTap`).
    @Entry var threadChatMenu: ThreadChatMenuPresenter?
}
