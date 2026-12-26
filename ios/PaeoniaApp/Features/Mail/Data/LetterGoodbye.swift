import Foundation

/// The goodbye a hidden letter waits for. Such a letter arrives on the partners' first evening
/// apart, and never goes at once, because they may still sit together.
nonisolated struct LetterGoodbye: Codable, Hashable, Sendable {
    /// The last day they are together.
    let day: LockScreenCalendarDate
    /// The saved visits that end on `day`.
    let visitIDs: Set<UUID>

    /// Late enough that the one who travels is usually home.
    private static let arrival = DateComponents(hour: 21, minute: 15)
    /// They still spend an evening together when it is closer than this.
    private static let shortestWait: TimeInterval = 3 * 3_600
    /// The server refuses a letter that waits more than a year.
    static let furthestDays = 360

    /// When the letter arrives unless its author picks a time: 21:15 on the day they say goodbye,
    /// or on the first later evening that is at least three hours after `now`. That moment stays
    /// when it is between 21:15 and midnight in `partnerZone`, still their first evening apart.
    /// Otherwise it is the first 21:15 there after it, so it is never earlier.
    func evening(after now: Date, partnerZone: TimeZone? = nil, calendar: Calendar = .current) -> Date {
        let goodbye = day.startOfDay(in: calendar) ?? now
        let soonest = max(goodbye, now.addingTimeInterval(Self.shortestWait))
        let here = calendar.nextDate(after: soonest, matching: Self.arrival, matchingPolicy: .nextTime)
            ?? soonest.addingTimeInterval(86_400)
        guard let partnerZone else { return here }
        var theirs = calendar
        theirs.timeZone = partnerZone
        let clock = theirs.dateComponents([.hour, .minute], from: here)
        if let hour = clock.hour, let minute = clock.minute, (hour, minute) >= (21, 15) { return here }
        return theirs.nextDate(after: here, matching: Self.arrival, matchingPolicy: .nextTime) ?? here
    }

    /// When a letter arrives that was set for `asked` while they were to part on `earlier`, now that
    /// they part on `day`. The server moves a letter that is already hidden the same way
    /// (`goodbyeLetterTime` in `backend/convex/lib/letters.ts`): `asked` stays while they have parted
    /// by then, and otherwise it is the next such time in `zone`. One picked for their last day may
    /// come on the new last day. One for after it waits until the evening they part.
    func arrival(asked: Date, before earlier: LetterGoodbye, zone: TimeZone, calendar: Calendar = .current) -> Date {
        guard let start = day.startOfDay(in: calendar) else { return asked }
        let wasForApart = LockScreenCalendarDate(containing: asked, in: calendar) > earlier.day
        let evening = calendar.nextDate(after: start, matching: Self.arrival, matchingPolicy: .nextTime)
        let soonest = wasForApart ? evening ?? start : start
        guard asked < soonest else { return asked }
        var theirs = calendar
        theirs.timeZone = zone
        let clock = theirs.dateComponents([.hour, .minute], from: asked)
        // The search starts after the date it is given, and `soonest` itself is soon enough.
        return theirs.nextDate(after: soonest.addingTimeInterval(-1), matching: clock, matchingPolicy: .nextTime)
            ?? soonest
    }

    /// The times the author can pick: never before the day they part, nor later than the server lets
    /// a letter wait. `arrival`, the one it has, is always among them.
    func pickable(now: Date, arrival: Date, calendar: Calendar = .current) -> ClosedRange<Date> {
        let soonest = max(day.startOfDay(in: calendar) ?? now, now.addingTimeInterval(60))
        let latest = max(now.addingTimeInterval(365 * 86_400), arrival)
        return min(soonest, arrival)...max(latest, soonest)
    }

    /// From when a letter would no longer arrive on the day they part, 18:15 that day.
    func offerEnds(calendar: Calendar = .current) -> Date {
        let start = day.startOfDay(in: calendar) ?? .distantPast
        return evening(after: start, calendar: calendar).addingTimeInterval(-Self.shortestWait)
    }
}

/// What the server gets with a hidden letter. When either partner makes the visit longer, it moves
/// the letter by itself, also while the author's phone is off (`LetterGoodbye.arrival`).
nonisolated struct SentGoodbye: Codable, Equatable, Sendable {
    let visitIDs: [UUID]
    let lastDay: LockScreenCalendarDate
    /// The clock the page told the time on.
    let timeZoneID: String
    let authorTimeZoneID: String

    enum CodingKeys: String, CodingKey {
        case visitIDs = "visit_ids"
        case lastDay = "last_day"
        case timeZoneID = "time_zone"
        case authorTimeZoneID = "author_time_zone"
    }

    init(_ goodbye: LetterGoodbye, arrives: LetterDelivery, partnerZone: TimeZone?) {
        visitIDs = goodbye.visitIDs.sorted { $0.uuidString < $1.uuidString }
        lastDay = goodbye.day
        authorTimeZoneID = TimeZone.current.identifier
        timeZoneID = arrives.toldZone(partnerZone: partnerZone)?.identifier ?? authorTimeZoneID
    }
}

nonisolated extension LetterDelivery {
    /// The partner's zone when a hidden letter's time is told on their clock. Nil when it is told on
    /// the author's, also while the two clocks show the same.
    func toldZone(partnerZone: TimeZone?) -> TimeZone? {
        guard case let .at(date) = self, let partnerZone, !date.hasSameClock(in: partnerZone) else { return nil }
        return partnerZone
    }
}

nonisolated extension Date {
    /// Clocks in `timeZone` and in `here` show the same time at this moment. Two zones can do so
    /// for only part of the year.
    func hasSameClock(in timeZone: TimeZone, as here: TimeZone = .current) -> Bool {
        timeZone.secondsFromGMT(for: self) == here.secondsFromGMT(for: self)
    }
}
