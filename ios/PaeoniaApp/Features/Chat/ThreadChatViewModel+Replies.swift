import Foundation

// MARK: - Replies

extension ThreadChatViewModel {
    /// Only messages the server has can be replied to. A message still sending has no id there yet.
    /// A call's row and an ask to talk take no replies, and so no reactions either. A view-once
    /// photo or video takes none, so no quote of it outlasts it.
    func canReply(to message: ThreadChatMessage) -> Bool {
        message.delivery == .sent && !message.isDeleted && message.threadID != nil && !message.isCallOrTalk
            && !message.isViewOnce
    }

    /// Either answer on the page can be replied to, once the user can read it.
    func canReply(to answer: DailyQuestionAnswerDetail) -> Bool {
        answer.canViewAnswer && isChatAvailable
    }

    func setReplyTarget(_ message: ThreadChatMessage) {
        guard canReply(to: message) else { return }
        startReply(.message(message))
    }

    func setReplyTarget(_ answer: DailyQuestionAnswerDetail) {
        guard canReply(to: answer) else { return }
        startReply(.answer(answer))
    }

    private func startReply(_ target: ThreadChatReplyTarget) {
        // The composer holds the edited text, so a reply waits until the edit is done.
        guard editTarget == nil else { return }
        replyTarget = target
        composerFocusRequest += 1
    }

    func cancelReply() {
        replyTarget = nil
    }

    /// The message a reply points at, when it is still in the chat.
    func message(withID id: UUID) -> ThreadChatMessage? {
        messages.first { $0.id == id }
    }
}
