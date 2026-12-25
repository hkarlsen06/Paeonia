#if WIDGET_EXTENSION
import Foundation

// Words the Lock Screen and Home Screen widgets share. A widget never gets the partner's name, so
// the words say they, them and their. Bokmål says de, dem and deres, or "partneren din" where those
// can be read as something else.

extension LockScreenQuestionState {
    /// The status line, such as "They answered". It never has a word of an answer.
    var text: String {
        switch self {
        case .waiting: String(localized: .widgetLockScreenQuestionWaiting)
        case .partnerAnswered: String(localized: .widgetLockScreenQuestionPartnerAnswered)
        case .waitingForPartner: String(localized: .widgetLockScreenQuestionWaitingForPartner)
        case .bothAnswered: String(localized: .widgetLockScreenQuestionBothAnswered)
        }
    }
}

extension LockScreenCountdown.Remaining {
    /// "Today", "Tomorrow" or "12 days".
    var text: String {
        switch self {
        case .today: String(localized: .widgetLockScreenCountdownToday)
        case .tomorrow: String(localized: .widgetLockScreenCountdownTomorrow)
        case let .days(days): String(localized: .widgetLockScreenCountdownDays(days))
        }
    }
}

extension LockScreenDateItem {
    /// "Trip to Bergen", "Your birthday", "Their birthday" or "Together again".
    var title: String {
        switch kind {
        case let .countdown(title): title
        case .birthday(isMine: true): String(localized: .widgetHomeCountdownBirthdayYours)
        case .birthday(isMine: false): String(localized: .widgetHomeCountdownBirthdayPartner)
        case .visit: String(localized: .widgetHomeCountdownVisit)
        }
    }

    /// Only the countdown title is the couple's own text, so only it is hidden on a locked phone.
    var isPrivateTitle: Bool {
        if case .countdown = kind { return true }
        return false
    }

    var symbol: String {
        switch kind {
        case .countdown: "calendar"
        case .birthday: "gift.fill"
        case .visit: "person.2.fill"
        }
    }
}
#endif
