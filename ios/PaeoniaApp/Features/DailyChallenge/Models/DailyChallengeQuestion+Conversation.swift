import Foundation

nonisolated extension DailyChallengeQuestion {
    /// The question on a card, where there is room for the short version only.
    var cardPrompt: String {
        shortPrompt.isEmpty ? prompt : shortPrompt
    }

    func conversationActivityDate(messageDate: Date?) -> Date {
        max(latestAnswerDate, isChatAvailable ? messageDate ?? .distantPast : .distantPast)
    }

    /// Partner content enters the list only after this round has been revealed, and stays
    /// sealed until the user has seen it (`seen`, as in `hasNewPartnerAnswer(seen:)`).
    func answerPreview(participants: DailyChallengeParticipants, seen: Set<UUID>) -> DailyRowPreview? {
        let answers = [ownAnswerDetail, hasRevealedPartnerAnswer ? partnerAnswerDetail : nil]
            .compactMap { $0 }.filter(\.canViewAnswer)
        guard let answer = answers.max(by: { $0.answeredAt < $1.answeredAt }) else { return nil }
        let text: String
        if answer.unreadable == true {
            text = String(localized: .dailyAnswerUnavailableHere)
        } else if let body = answer.textBody?.trimmedNonEmpty {
            text = body
        } else if let option = answer.selectedOptionLabel?.trimmedNonEmpty {
            text = option
        } else if let selected = answer.selectedUserID {
            text = selected == participants.currentUserID
                ? participants.currentDisplayName ?? String(localized: .chatsCoupleChatYou)
                : participants.partnerName
        } else if answer.hasMedia {
            text = String(localized: .chatsMediaAnswerPreview)
        } else {
            return nil
        }
        let sender = answer.isOwnAnswer ? String(localized: .chatsCoupleChatYou) : participants.partnerName
        return DailyRowPreview(
            isOwn: answer.isOwnAnswer, sender: sender, body: text,
            isSealed: !answer.isOwnAnswer && hasNewPartnerAnswer(seen: seen)
        )
    }
}
