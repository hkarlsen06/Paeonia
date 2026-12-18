import Foundation

nonisolated extension Visit {
    /// The first day, at the start of the day on this phone's calendar.
    func startDay(calendar: Calendar = .current) -> Date? {
        LockScreenCalendarDate(startDate)?.startOfDay(in: calendar)
    }

    func endDay(calendar: Calendar = .current) -> Date? {
        LockScreenCalendarDate(endDate)?.startOfDay(in: calendar)
    }

    /// The first and last day in the phone's language, such as Fri 20 to Mon 23 Nov, or one
    /// day when the visit is a single day.
    func dateRangeText(calendar: Calendar = .current) -> String {
        guard let start = startDay(calendar: calendar), let end = endDay(calendar: calendar) else { return "" }
        guard end > start else {
            return start.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
        }
        var style = Date.IntervalFormatStyle().weekday(.abbreviated).day().month(.abbreviated)
        style.calendar = calendar
        style.timeZone = calendar.timeZone
        return (start..<end).formatted(style)
    }

    /// The Us tab card's dates, such as 31 Dec to 3 Jan, or 20 to 23 Mar within one month. The
    /// countdown above them gives the day, so they skip the weekdays, and the year unless the
    /// visit starts a year or more from `now`.
    func shortDateRangeText(now: Date = Date(), calendar: Calendar = .current) -> String {
        guard let start = startDay(calendar: calendar), let end = endDay(calendar: calendar) else { return "" }
        var day = Date.FormatStyle.dateTime.day()
        day.calendar = calendar
        day.timeZone = calendar.timeZone
        var dayAndMonth = day.month(.abbreviated)
        let yearAway = calendar.date(byAdding: .year, value: 1, to: now) ?? .distantFuture
        let isYearAway = start >= yearAway
        if isYearAway { dayAndMonth = dayAndMonth.year() }
        guard end > start else { return start.formatted(dayAndMonth) }
        guard !isYearAway, calendar.isDate(start, equalTo: end, toGranularity: .month) else {
            return String(localized: .homeVisitDateRange(start.formatted(dayAndMonth), end.formatted(dayAndMonth)))
        }
        // Name the month once, on the end where this language puts it: Mar 20 to 23, 20. til 23. mars.
        let pattern = DateFormatter.dateFormat(fromTemplate: "dMMM", options: 0, locale: .current) ?? ""
        let monthAt = pattern.firstIndex(of: "M") ?? pattern.endIndex
        let monthFirst = monthAt < (pattern.firstIndex(of: "d") ?? pattern.endIndex)
        return String(localized: .homeVisitDateRange(
            start.formatted(monthFirst ? dayAndMonth : day), end.formatted(monthFirst ? day : dayAndMonth)
        ))
    }

    /// "Together until Thu 12 Nov", the Us tab card's title while the partners are together
    /// until `lastDay`.
    static func togetherUntilTitle(_ lastDay: LockScreenCalendarDate, calendar: Calendar = .current) -> String {
        guard let end = lastDay.startOfDay(in: calendar) else { return String(localized: .visitCountdownOngoing) }
        let style = Date.FormatStyle.dateTime.weekday(.abbreviated).day().month(.abbreviated)
        return String(localized: .visitCountdownTogetherUntil(end.formatted(style)))
    }

    /// The dates timeline row: "Together in Bergen", or "Together again" without a place.
    var timelineTitle: String {
        if unreadable == true { return String(localized: .visitsPlaceUnavailableHere) }
        guard let place else { return String(localized: .visitTimelineTitle) }
        return String(localized: .visitTimelineTitlePlace(place.shortName))
    }
}

nonisolated extension Visit.Phase {
    /// "12 days to go", "Tomorrow" or "You're together". Nil once the visit is over, since
    /// the card and the visit screen only show a visit that is not.
    var headline: String? {
        switch self {
        case .upcoming(days: 1):
            String(localized: .visitCountdownTomorrow)
        case let .upcoming(days):
            String(localized: .visitCountdownDays(days.formatted()))
        case .ongoing:
            String(localized: .visitCountdownOngoing)
        case .ended:
            nil
        }
    }
}
