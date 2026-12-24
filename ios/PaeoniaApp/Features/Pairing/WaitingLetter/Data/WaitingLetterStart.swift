import Foundation

/// The beginnings of the sentences, in the order they are offered. The light ones come first.
/// Each reads on into what the person writes, in both languages. None is about sex or attraction,
/// because a private topic needs the partner's own yes, and there is no partner here yet.
nonisolated enum WaitingLetterStart: String, Codable, CaseIterable, Sendable {
    case laughAbout, knewWhen, thinkOf, smallThing, firstNoticed, safeWhen, neverTold
    case thankYou, proudWhen, ordinaryDay, becauseOfYou, lookForward, oneDay, missWhen

    var phrase: LocalizedStringResource {
        switch self {
        case .laughAbout: .waitingLetterStartLaughAbout
        case .knewWhen: .waitingLetterStartKnewWhen
        case .thinkOf: .waitingLetterStartThinkOf
        case .smallThing: .waitingLetterStartSmallThing
        case .firstNoticed: .waitingLetterStartFirstNoticed
        case .safeWhen: .waitingLetterStartSafeWhen
        case .neverTold: .waitingLetterStartNeverTold
        case .thankYou: .waitingLetterStartThankYou
        case .proudWhen: .waitingLetterStartProudWhen
        case .ordinaryDay: .waitingLetterStartOrdinaryDay
        case .becauseOfYou: .waitingLetterStartBecauseOfYou
        case .lookForward: .waitingLetterStartLookForward
        case .oneDay: .waitingLetterStartOneDay
        case .missWhen: .waitingLetterStartMissWhen
        }
    }
}
