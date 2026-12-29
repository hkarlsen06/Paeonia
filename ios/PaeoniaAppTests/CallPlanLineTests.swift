import Foundation
@testable import PaeoniaApp
import Testing

struct CallPlanLineTests {
    private let oslo = TimeZone(identifier: "Europe/Oslo") ?? .current

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = oslo
        return calendar
    }

    private var nextAt: Date {
        // swiftlint:disable:next number_separator
        calendar.date(from: DateComponents(year: 2026, month: 11, day: 25, hour: 20)) ?? .now
    }

    private func line(partnerZone: String) -> CallPlanLine? {
        let plan = CallPlan(
            id: UUID(), title: nil, repeats: .weekly, nextAt: nextAt, lastOccurrenceAt: nil,
            talkedOccurrenceAt: nil, talkedSeconds: nil, fromAsk: false, savedByMe: true, localTime: "20:00",
            weekday: 2, timeZoneID: oslo.identifier, revision: 1)
        return CallPlanLine.make(
            plan, now: nextAt.addingTimeInterval(-2 * 86_400), calendar: calendar,
            partnerTimeZone: TimeZone(identifier: partnerZone), partnerName: "Robin")
    }

    @Test func thePartnersClockShowsOnlyWhenItReadsDifferently() {
        // Same zone, so Robin's clock says what this person's says.
        #expect(line(partnerZone: "Europe/Oslo")?.partnerTime == nil)
        // Another zone with the same offset that day also reads 20:00.
        #expect(line(partnerZone: "Europe/Stockholm")?.partnerTime == nil)
        // New York is six hours behind.
        let newYork = line(partnerZone: "America/New_York")?.partnerTime
        #expect(newYork != nil)
        #expect(newYork?.contains("Robin") == true)
    }

    @Test func aTimeThatPassedBeforeMidnightWasYesterday() {
        let passed = nextAt.addingTimeInterval(3 * 3_600)
        let afterMidnight = passed.addingTimeInterval(90 * 60)
        let earlier = CallPlanLine.when(passed, now: afterMidnight, calendar: calendar)
        let now = CallPlanLine.when(afterMidnight, now: afterMidnight, calendar: calendar)
        #expect(earlier == String(localized: .callsPlanYesterday))
        #expect(now == String(localized: .callsPlanToday))
    }

    @Test func tonightSuggestsAWholeHalfHour() {
        let now = nextAt.addingTimeInterval(-3_600 + 15)
        let suggestion = TalkTonight.suggestion(after: now, calendar: calendar)
        #expect(suggestion == nextAt.addingTimeInterval(-1_800))
    }

    @Test func thePlanFormsDaysStartOnTheLocalesFirstDay() {
        var monday = Calendar(identifier: .gregorian)
        monday.firstWeekday = 2
        #expect(CallPlanEditor.weekdays(in: monday) == [1, 2, 3, 4, 5, 6, 0])
        var sunday = Calendar(identifier: .gregorian)
        sunday.firstWeekday = 1
        #expect(CallPlanEditor.weekdays(in: sunday) == [0, 1, 2, 3, 4, 5, 6])
    }

    /// The server reads the date as Gregorian. Year 2569 made every change to the plan fail.
    @MainActor
    @Test(arguments: [Calendar.Identifier.gregorian, .buddhist, .islamicUmmAlQura, .persian])
    func aOneTimePlanKeepsItsDateOnEveryCalendar(_ identifier: Calendar.Identifier) {
        var phone = Calendar(identifier: identifier)
        phone.timeZone = oslo
        let plan = CallPlan(
            id: UUID(), title: nil, repeats: .once, nextAt: nextAt, lastOccurrenceAt: nil,
            talkedOccurrenceAt: nil, talkedSeconds: nil, fromAsk: true, savedByMe: true, localTime: "20:00",
            weekday: nil, timeZoneID: oslo.identifier, revision: 1)
        let editor = CallPlanEditor(
            target: .edit(plan, occurrence: nextAt), partnerName: "Robin", calendar: phone)
        #expect(editor.oneOffDate == "2026-11-25")
    }
}
