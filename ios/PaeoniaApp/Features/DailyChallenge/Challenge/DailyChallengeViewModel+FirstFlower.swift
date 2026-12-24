import Foundation

/// When the couple's first flower opens, and what comes after sharing something until then.
extension DailyChallengeViewModel {
    enum FirstFlower {
        case notYet
        /// The two have both answered some question. The user's answer may still be on its way out, or
        /// the partner's is still to be read.
        case onItsWay
        /// The user has read both answers.
        case due
    }

    var firstFlower: FirstFlower {
        let questions = snapshot.questions + topicQuestions.values
        if questions.contains(where: { $0.hasRevealedPartnerAnswer && !hasNewPartnerAnswer($0) }) { return .due }
        let isOnItsWay = questions.contains { $0.hasPartnerAnswer && ($0.hasOwnAnswer || isSending($0.id)) }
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
