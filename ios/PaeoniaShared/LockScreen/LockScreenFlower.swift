import Foundation

/// The Home Screen flower widget: what the couple's flower counts down to, and in how many days.
nonisolated struct LockScreenFlower: Equatable, Sendable {
    enum Subject: Equatable, Sendable {
        /// The partners are on a visit, so the flower stays open until it is over.
        case together
        case date(LockScreenDateItem)
        /// For a couple with no other date.
        case anniversary(years: Int)
        case daysTogether(Int)
    }

    let subject: Subject
    let daysLeft: Int

    /// Nil when the couple has no date at all, not even the day they got together.
    init?(snapshot: LockScreenSnapshot, choiceID: String?, now: Date, calendar: Calendar) {
        let today = LockScreenCalendarDate(containing: now, in: calendar)
        let items = LockScreenDates.items(in: snapshot.dates, today: today)
        let picked = items.first { $0.id == choiceID }
        if picked == nil, snapshot.dates.visits.contains(where: { $0.startDate <= today && today <= $0.endDate }) {
            self.init(subject: .together, daysLeft: 0)
        } else if let item = picked ?? items.first {
            self.init(subject: .date(item), daysLeft: item.daysRemaining)
        } else if let startedOn = snapshot.startedOn {
            self = Self.milestone(after: startedOn, today: today)
        } else {
            return nil
        }
    }

    private init(subject: Subject, daysLeft: Int) {
        self.subject = subject
        self.daysLeft = daysLeft
    }

    /// The next anniversary or round number of days, today included.
    private static func milestone(after startedOn: LockScreenCalendarDate, today: LockScreenCalendarDate) -> Self {
        let next = startedOn.nextOccurrence(repeating: .yearly, onOrAfter: today)
        let years = max(next.index, 1)
        let anniversary = Self(
            subject: .anniversary(years: years),
            daysLeft: today.days(until: startedOn.occurrence(years, repeating: .yearly)))
        let days = startedOn.days(until: today)
        guard let round = LockScreenDaysTogether.fixedMilestones.first(where: { $0 >= days }),
              round - days < anniversary.daysLeft
        else { return anniversary }
        return Self(subject: .daysTogether(round), daysLeft: round - days)
    }
}
