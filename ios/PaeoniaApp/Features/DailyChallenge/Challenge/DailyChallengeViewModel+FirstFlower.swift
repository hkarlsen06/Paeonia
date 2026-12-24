import Foundation

/// When the couple's first flower opens, and what comes after sharing something until then.
extension DailyChallengeViewModel {
    enum FirstFlower {
        case notYet
        /// The two have both answered a daily question. The user's answer may still be on its way out,
        /// or the partner's is still to be read. A topic question never counts here, because its answer
        /// can stay unread for weeks and the asks would wait as long.
        case onItsWay
        /// The user has read both answers to some question.
        case due
    }

    var firstFlower: FirstFlower {
        // The server drops a question from today's list at midnight once both have answered it, so an
        // answer read the next morning is only in `seenPartnerAnswerIDs`. The questions still tell of
        // an answer read on another phone.
        let questions = snapshot.questions + topicQuestions.values
        if !seenPartnerAnswerIDs.isEmpty
            || questions.contains(where: { $0.hasRevealedPartnerAnswer && !hasNewPartnerAnswer($0) }) { return .due }
        let isOnItsWay = snapshot.questions.contains { $0.hasPartnerAnswer && ($0.hasOwnAnswer || isSending($0.id)) }
        return isOnItsWay ? .onItsWay : .notYet
    }

    enum AfterSharing {
        /// The asks about notifications and location (`RootPairingPermissionPrimerCoordinator`).
        case asks
        /// The flower asks about notifications itself, so the asks wait for it.
        case firstFlower
        /// For a couple that has not waited for its flower, because it paired in an older version.
        case firstDayEnding
    }

    /// `closesFirstDay` is true for the question the first day opened, once it is answered.
    func afterSharing(
        awaitsFirstFlower: Bool, closesFirstDay: Bool = false, awaitsPartner: Bool = false
    ) -> AfterSharing {
        guard !awaitsFirstFlower else { return firstFlower == .notYet ? .asks : .firstFlower }
        return closesFirstDay && !awaitsPartner && homeCardState.hasPartnerAnsweredToday ? .firstDayEnding : .asks
    }
}
