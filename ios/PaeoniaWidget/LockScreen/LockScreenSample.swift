#if WIDGET_EXTENSION
import Foundation

extension LockScreenSnapshot {
    /// Made-up values for the widget picker and Xcode previews. A widget on the
    /// Lock Screen never shows these. It shows the neutral state until real data arrives.
    static func sample(now: Date, daysToTrip: Double = 12, calendar: Calendar = .current) -> LockScreenSnapshot {
        let dayLength: TimeInterval = 24 * 60 * 60
        let startOfToday = calendar.startOfDay(for: now)
        let partnerTimeZoneID = "Asia/Tokyo"
        // The weather stands beside the partner's time, so it can't show a sun at 11 PM.
        let isDaylight = LockScreenPartnerClock(timeZoneID: partnerTimeZoneID)?.isDaytime(at: now) ?? true
        return LockScreenSnapshot(
            generatedAt: now,
            partner: Partner(timeZoneID: partnerTimeZoneID),
            startedOn: LockScreenCalendarDate(containing: now.addingTimeInterval(-412 * dayLength), in: calendar),
            dates: sampleDates(now: now, daysToTrip: daysToTrip, calendar: calendar),
            distance: Distance(meters: 7_750_000, asOf: now),
            coupleDay: CoupleDay(
                localDate: "",
                startsAt: startOfToday,
                endsAt: startOfToday.addingTimeInterval(dayLength)
            ),
            streak: Streak(currentCount: 12, meActiveToday: true, partnerActiveToday: true),
            dailyQuestion: DailyQuestion(meAnswered: false, partnerAnswered: true),
            games: Games(myTurnCount: 1, firstMyTurnKind: "ludo"),
            battery: Battery(level: 64, charging: false, reportedAt: now),
            weather: Weather(
                temperatureC: 21, condition: "mostlyClear", symbol: isDaylight ? "sun.max.fill" : "moon.stars.fill",
                isDaylight: isDaylight, reportedAt: now
            ),
            knowsDates: true
        )
    }

    /// A trip, an anniversary that repeats every year and a birthday, for the countdown widget.
    private static func sampleDates(now: Date, daysToTrip: Double, calendar: Calendar) -> Dates {
        let dayLength: TimeInterval = 24 * 60 * 60
        func day(_ offset: Double) -> LockScreenCalendarDate {
            LockScreenCalendarDate(containing: now.addingTimeInterval(offset * dayLength), in: calendar)
        }
        let created = now.addingTimeInterval(-30 * dayLength)
        return Dates(
            countdowns: [
                DatedCountdown(
                    id: "sample", title: String(localized: .widgetSampleTripTitle), targetDate: day(daysToTrip),
                    repeats: nil, createdAt: created
                ),
                DatedCountdown(
                    id: "anniversary", title: String(localized: .widgetSampleFirstDateTitle), targetDate: day(-300),
                    repeats: .yearly, createdAt: created
                ),
            ],
            birthdays: [Birthday(isMine: false, birthday: day(40 - 9_000))]
        )
    }
}
#endif
