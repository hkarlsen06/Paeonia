import Foundation

/// One row of the milestones timeline and the Home tile: a relationship milestone, a
/// countdown the couple added, a partner's birthday, or a visit.
nonisolated struct CoupleDateEvent: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        case milestone(RelationshipMilestone.Kind)
        case countdown(CustomCountdown)
        case birthday(userID: UUID)
        /// On its first day. It counts as today while it is ongoing.
        case visit(Visit)
    }

    let kind: Kind
    /// Start of the day, in the calendar used to compute it.
    let date: Date
    /// Whole calendar days from today. `0` on the day, negative once it has passed.
    let daysRemaining: Int

    var id: String {
        switch kind {
        case .milestone:
            "milestone-\(date.timeIntervalSinceReferenceDate)"
        case let .countdown(countdown):
            "countdown-\(countdown.id.uuidString)"
        case let .birthday(userID):
            "birthday-\(userID.uuidString)-\(date.timeIntervalSinceReferenceDate)"
        case let .visit(visit):
            "visit-\(visit.id.uuidString)"
        }
    }

    /// Breaks ties on the same day, so the order doesn't jump between renders.
    fileprivate var sortRank: Int {
        switch kind {
        case .milestone: 0
        case .birthday: 1
        case .countdown: 2
        case .visit: 3
        }
    }

    fileprivate static func chronological(_ lhs: CoupleDateEvent, _ rhs: CoupleDateEvent) -> Bool {
        if lhs.date != rhs.date { return lhs.date < rhs.date }
        if lhs.sortRank != rhs.sortRank { return lhs.sortRank < rhs.sortRank }
        return lhs.id < rhs.id
    }
}

/// Pure merge of the milestones from the start date with the couple's own countdowns and
/// birthdays. Free of SwiftUI so it is unit tested directly.
nonisolated struct CoupleDateTimeline {
    private let milestones: RelationshipMilestoneCalculator

    init(calendar: Calendar = .current) {
        milestones = RelationshipMilestoneCalculator(calendar: calendar)
    }

    private var calendar: Calendar {
        milestones.calendar
    }

    /// The soonest event that is today or later, for the Home tile.
    func next(startedOn: String?, dates: CoupleDates, now: Date = Date()) -> CoupleDateEvent? {
        upcoming(startedOn: startedOn, dates: dates, now: now, milestoneLimit: 1).first
    }

    /// Events today or later, soonest first: the next `milestoneLimit` milestones, every
    /// countdown that hasn't passed, each partner's next birthday, and every visit that
    /// isn't over.
    func upcoming(
        startedOn: String?,
        dates: CoupleDates,
        visits: [Visit] = [],
        now: Date = Date(),
        milestoneLimit: Int
    ) -> [CoupleDateEvent] {
        let today = calendar.startOfDay(for: now)
        let milestoneEvents = startedOn
            .map { milestones.upcomingMilestones(startedOn: $0, now: now, limit: milestoneLimit) } ?? []
        let countdownEvents = countdownEvents(dates, today: today).filter { $0.daysRemaining >= 0 }
        let birthdayEvents = dates.birthdays.compactMap { userID, birthday in
            nextBirthday(userID: userID, birthday: birthday, today: today)
        }
        let visitEvents = visitEvents(visits, today: today).filter { $0.daysRemaining >= 0 }
        return (milestoneEvents.map(Self.event) + countdownEvents + birthdayEvents + visitEvents)
            .sorted(by: CoupleDateEvent.chronological)
    }

    /// The last `limit` events before today, oldest first: past milestones, countdowns
    /// whose day has gone, and visits that are over. Birthdays and repeating countdowns come
    /// back, so only the next one shows.
    func past(
        startedOn: String?,
        dates: CoupleDates,
        visits: [Visit] = [],
        now: Date = Date(),
        limit: Int
    ) -> [CoupleDateEvent] {
        let today = calendar.startOfDay(for: now)
        let milestoneEvents = startedOn
            .map { milestones.pastMilestones(startedOn: $0, now: now, limit: limit) } ?? []
        let countdownEvents = countdownEvents(dates, today: today).filter { $0.daysRemaining < 0 }
        let visitEvents = visitEvents(visits, today: today).filter { $0.daysRemaining < 0 }
        return Array(
            (milestoneEvents.map(Self.event) + countdownEvents + visitEvents)
                .sorted(by: CoupleDateEvent.chronological)
                .suffix(limit)
        )
    }

    /// The next time `birthday` (`yyyy-MM-dd`) comes around, today included. A 29 February
    /// birthday falls on 28 February in other years.
    func nextBirthday(userID: UUID, birthday: String, today: Date) -> CoupleDateEvent? {
        repeatingEvent(.birthday(userID: userID), isoDate: birthday, repeats: .yearly, today: today)
    }

    /// An event for the next time a repeating date comes around, today included. A date
    /// still ahead is its own first occurrence. The rule is
    /// `LockScreenCalendarDate.nextOccurrence`, shared with the widgets and mirrored by
    /// `backend/convex/lib/coupleDates.ts`, so birthdays and repeating countdowns agree
    /// everywhere, short months included.
    private func repeatingEvent(
        _ kind: CoupleDateEvent.Kind,
        isoDate: String,
        repeats: CountdownRepeat,
        today: Date
    ) -> CoupleDateEvent? {
        let todayDate = LockScreenCalendarDate(containing: today, in: calendar)
        guard let original = LockScreenCalendarDate(isoDate),
              let date = original.nextOccurrence(repeating: repeats, onOrAfter: todayDate).date.startOfDay(in: calendar)
        else { return nil }
        return CoupleDateEvent(kind: kind, date: date, daysRemaining: milestones.days(from: today, to: date))
    }

    /// A countdown that repeats is never past: it shows its next occurrence.
    private func countdownEvents(_ dates: CoupleDates, today: Date) -> [CoupleDateEvent] {
        dates.countdowns.compactMap { countdown in
            if let repeats = countdown.repeats {
                return repeatingEvent(
                    .countdown(countdown), isoDate: countdown.targetDate, repeats: repeats, today: today
                )
            }
            guard let date = milestones.startOfDay(fromISODate: countdown.targetDate) else { return nil }
            return CoupleDateEvent(
                kind: .countdown(countdown),
                date: date,
                daysRemaining: milestones.days(from: today, to: date)
            )
        }
    }

    /// A visit sits on its first day. While it is ongoing it counts as today, so it stays with
    /// what's ahead until its last day has passed.
    private func visitEvents(_ visits: [Visit], today: Date) -> [CoupleDateEvent] {
        let todayDate = LockScreenCalendarDate(containing: today, in: calendar)
        return visits.compactMap { visit in
            guard let date = visit.startDay(calendar: calendar) else { return nil }
            let daysRemaining = switch visit.phase(on: todayDate) {
            case let .upcoming(days): days
            case .ongoing: 0
            case .ended: milestones.days(from: today, to: date)
            }
            return CoupleDateEvent(kind: .visit(visit), date: date, daysRemaining: daysRemaining)
        }
    }

    private static func event(_ milestone: RelationshipMilestone) -> CoupleDateEvent {
        CoupleDateEvent(kind: .milestone(milestone.kind), date: milestone.date, daysRemaining: milestone.daysRemaining)
    }
}
