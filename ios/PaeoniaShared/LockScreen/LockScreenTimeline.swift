import Foundation

/// When a Lock Screen timeline needs another entry without asking the server.
/// Entries are free. Reloads cost the widget's daily budget, the same budget
/// the partner's pushes need, so the timeline never reloads just to check.
nonisolated enum LockScreenTimeline {
    /// Midnights scheduled ahead. Only the calendar changes the widgets on its
    /// own, so a full timeline reloads about once a week. Pushes, and the app as
    /// it leaves the foreground, bring every other change.
    static let daysAhead = 7
    /// Reload sooner while there is nothing to show, or iOS keeps the widgets' files closed. A first
    /// fetch that runs out of time would otherwise leave a new widget empty for a week.
    static let emptyReloadInterval: TimeInterval = 15 * 60

    /// Now, the next `daysAhead` local midnights, the end of the couple's day,
    /// and when the partner's battery and weather get too old to show. Days together and countdowns change at
    /// midnight. Streak and question flags reset when the couple's day ends.
    static func entryDates(for snapshot: LockScreenSnapshot?, now: Date, calendar: Calendar) -> [Date] {
        let week = midnights(daysAhead, after: now, calendar: calendar)
        var dates = [now] + week
        if let endsAt = snapshot?.coupleDay?.endsAt, endsAt > now {
            dates.append(endsAt)
        }
        let expiries = [
            LockScreenBattery.expiry(of: snapshot?.battery), LockScreenWeather.expiry(of: snapshot?.weather),
            snapshot?.privateDetailsExpireAt, snapshot?.locationExpiresAt, snapshot?.knowsDatesUntil,
        ].compactMap(\.self)
        dates += expiries.filter { now < $0 && $0 <= week.last ?? now }
        // iOS can put off the reload after a week. Until the dates run out the widget still counts down each
        // midnight, and then it drops them.
        if let limit = snapshot?.datesExpireAt, now < limit {
            let most = Int(WidgetSavedDates.lifetime / 86_400) + 1
            dates += midnights(most, after: now, calendar: calendar).filter { $0 < limit } + [limit]
        }
        return Array(Set(dates)).sorted()
    }

    /// When to rebuild the timeline: after the last entry of the week, or soon while there
    /// is nothing to show. The entries after that only cover for a late reload.
    static func reloadDate(
        for snapshot: LockScreenSnapshot?, entryDates: [Date], now: Date, calendar: Calendar
    ) -> Date {
        let week = midnights(daysAhead, after: now, calendar: calendar).last ?? now
        guard snapshot != nil, let last = entryDates.last(where: { $0 <= week }), last > now else {
            return now.addingTimeInterval(emptyReloadInterval)
        }
        return last
    }

    private static func midnights(_ count: Int, after now: Date, calendar: Calendar) -> [Date] {
        let today = calendar.startOfDay(for: now)
        return (1...count).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
    }
}
