import Foundation

extension ThreadChatViewModel {
    /// Every day of the question, oldest first. The server's list decides what exists and
    /// what is readable. The day the page was opened from fills in until it has answered.
    /// Empty in a memory's or a story's chat.
    var rounds: [DailyChallengeQuestion] {
        guard let question else { return [] }
        return DailyChatRounds.merged(loaded: loadedRounds, entry: question, serverConfirmed: roundsAreConfirmed)
    }

    /// A question's chat opens once any day of the question has both answers. A memory's or a
    /// story's chat is open to both partners from the start.
    var isChatAvailable: Bool {
        guard participants.currentUserID != nil else { return false }
        return question == nil || DailyChatRounds.isChatAvailable(rounds)
    }

    /// The days as the page draws them, with `reveal` the page's reveal of a partner's answer.
    func chatRounds(reveal: DailyChatRevealStage? = nil) -> [DailyChatRound] {
        let chatIsOpen = DailyChatRounds.isChatAvailable(rounds)
        return rounds.map {
            DailyChatRound(question: $0, participants: participants, chatIsOpen: chatIsOpen, reveal: reveal)
        }
    }

}
