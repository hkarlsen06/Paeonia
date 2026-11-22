import Foundation

/// Whether it is night where the partner is, so the app asks before it rings. The hours are the
/// night that quiet pushes use (`QUIET_NIGHT_START_HOUR` and `QUIET_NIGHT_END_HOUR` in
/// `backend/convex/lib/apns.ts`): from 22:00 until 07:00 on the partner's clock.
nonisolated enum CallNightCheck {
    static let startHour = 22
    static let endHour = 7

    static func isNight(at date: Date, in timeZone: TimeZone) -> Bool {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let hour = calendar.component(.hour, from: date)
        return hour >= startHour || hour < endHour
    }

    /// The first moment at or after `date` that is daytime, 07:00 to 22:00, on both clocks, worked
    /// out per time zone so daylight saving is right. A shared daytime starts when one of the two
    /// days starts, so only those moments are tried. Zones on Earth always share some daytime, but
    /// without any, it picks the start or the end of the person's own day, whichever cuts least into
    /// the partner's night.
    static func nextSharedDaytime(after date: Date, mine: TimeZone, partner: TimeZone) -> Date {
        let isShared = { (moment: Date) in !isNight(at: moment, in: mine) && !isNight(at: moment, in: partner) }
        if isShared(date) { return date }
        let starts = (dayStarts(after: date, in: mine) + dayStarts(after: date, in: partner)).sorted()
        if let shared = starts.first(where: isShared) { return shared }
        let myStart = dayStarts(after: date, in: mine).first ?? date
        let myLastMinute = dayEnds(after: date, in: mine).first.map { $0.addingTimeInterval(-60) } ?? date
        return [myStart, myLastMinute].min {
            minutesIntoNight(at: $0, in: partner) < minutesIntoNight(at: $1, in: partner)
        } ?? myStart
    }

    /// The next three times the day starts, 07:00, on the clock of `timeZone`, after `date`.
    private static func dayStarts(after date: Date, in timeZone: TimeZone) -> [Date] {
        times(hour: endHour, after: date, in: timeZone)
    }

    /// The next three times the night starts, 22:00, on the clock of `timeZone`, after `date`.
    private static func dayEnds(after date: Date, in timeZone: TimeZone) -> [Date] {
        times(hour: startHour, after: date, in: timeZone)
    }

    private static func times(hour: Int, after date: Date, in timeZone: TimeZone) -> [Date] {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        var found: [Date] = []
        var from = date.addingTimeInterval(-1)
        for _ in 0..<3 {
            guard let next = calendar.nextDate(
                after: from, matching: DateComponents(hour: hour, minute: 0, second: 0), matchingPolicy: .nextTime)
            else { break }
            found.append(next)
            from = next
        }
        return found
    }

    /// How far into the night `date` is on the clock of `timeZone`, counted from the nearer edge.
    /// Zero in the daytime.
    private static func minutesIntoNight(at date: Date, in timeZone: TimeZone) -> Int {
        guard isNight(at: date, in: timeZone) else { return 0 }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let parts = calendar.dateComponents([.hour, .minute], from: date)
        let minute = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        let sinceStart = (minute - startHour * 60 + 24 * 60) % (24 * 60)
        let untilEnd = (endHour * 60 - minute + 24 * 60) % (24 * 60)
        return min(sinceStart, untilEnd)
    }

    /// The partner's clock, such as "02:14", in the person's own locale.
    static func localTime(at date: Date, in timeZone: TimeZone) -> String {
        var style = Date.FormatStyle(date: .omitted, time: .shortened)
        style.timeZone = timeZone
        return date.formatted(style)
    }
}
