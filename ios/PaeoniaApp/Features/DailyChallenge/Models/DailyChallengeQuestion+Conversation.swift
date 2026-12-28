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
    /// `hasUnreadChat` is for a partner message the user has not opened under a newer answer.
    func answerPreview(
        participants: DailyChallengeParticipants, seen: Set<UUID>, hasUnreadChat: Bool = false
    ) -> DailyRowPreview? {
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
            isSealed: !answer.isOwnAnswer && hasNewPartnerAnswer(seen: seen),
            status: answer.isOwnAnswer
                ? ownAnswerStatus(isUnread: hasUnreadChat || hasNewPartnerAnswer(seen: seen))
                : hasNewPartnerAnswer(seen: seen) ? .received : .read,
            isAnswer: true
        )
    }

    /// Nil while something older from the partner is unread, as for a message
    /// (`ThreadChatSummary.status`). The server sends the user's own answer back once it has
    /// it, so one still on this phone never gets here.
    private func ownAnswerStatus(isUnread: Bool) -> ThreadChatStatus? {
        guard !isUnread else { return nil }
        return partnerHasOpenedOwnAnswer ? .opened : .sent
    }

    /// The partner's phone says so once the answer has been on its screen. They can open it
    /// only after answering themselves.
    var partnerHasOpenedOwnAnswer: Bool { ownAnswerSeenByPartnerAt != nil }

    /// The user answered last, and the partner had not opened that answer when this was read.
    var waitsForPartnerToOpen: Bool {
        guard let ownAnswer, let partnerAnswer else { return false }
        return !partnerHasOpenedOwnAnswer && ownAnswer.answeredAt > partnerAnswer.answeredAt
    }
}
