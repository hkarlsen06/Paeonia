import Foundation
import Testing
@testable import PaeoniaApp

struct LockScreenFlowerTests {
    typealias Support = LockScreenTestSupport

    private let calendar = Support.calendar("Europe/Oslo")

    private func flower(
        startedOn: LockScreenCalendarDate? = nil, visits: [LockScreenSnapshot.DatedVisit] = [],
        birthday: LockScreenCalendarDate? = nil, choiceID: String? = nil, on today: LockScreenCalendarDate
    ) -> LockScreenFlower? {
        var snapshot = Support.snapshot()
        snapshot.startedOn = startedOn
        snapshot.dates.visits = visits
        snapshot.dates.birthdays = birthday.map { [.init(isMine: false, birthday: $0)] } ?? []
        return LockScreenFlower(
            snapshot: snapshot, choiceID: choiceID,
            now: Support.date(today.year, today.month, today.day, in: calendar), calendar: calendar)
    }

    private let visit = LockScreenSnapshot.DatedVisit(
        id: "oslo", startDate: Support.day(2_027, 1, 10), endDate: Support.day(2_027, 1, 13), createdAt: .distantPast)

    @Test func staysOpenUntilTheVisitIsOver() {
        let birthday = Support.day(2_001, 1, 20)
        #expect(flower(visits: [visit], birthday: birthday, on: Support.day(2_027, 1, 9))?.daysLeft == 1)
        for day in 10...13 {
            let flower = flower(visits: [visit], birthday: birthday, on: Support.day(2_027, 1, day))
            #expect(flower?.subject == .together)
            #expect(flower?.daysLeft == 0)
        }
        #expect(flower(visits: [visit], birthday: birthday, on: Support.day(2_027, 1, 14))?.daysLeft == 6)
        // A widget set to the birthday counts down to it during the visit too.
        let picked = flower(
            visits: [visit], birthday: birthday, choiceID: "birthday:partner", on: Support.day(2_027, 1, 12))
        #expect(picked?.daysLeft == 8)
    }

    @Test func countsToTheNextAnniversaryOrRoundDayWithoutOtherDates() {
        // 2024 has a leap day, so three years are 1,096 days.
        let start = Support.day(2_024, 1, 8)
        #expect(flower(startedOn: start, on: Support.day(2_027, 1, 7))?.subject == .anniversary(years: 3))
        #expect(flower(startedOn: start, on: Support.day(2_027, 1, 7))?.daysLeft == 1)
        #expect(flower(startedOn: start, on: Support.day(2_027, 1, 8))?.daysLeft == 0)
        #expect(flower(startedOn: start, on: Support.day(2_027, 1, 9))?.subject == .anniversary(years: 4))

        let new = Support.day(2_026, 12, 24)
        #expect(flower(startedOn: new, on: Support.day(2_026, 12, 24))?.subject == .daysTogether(100))
        #expect(flower(startedOn: new, on: Support.day(2_026, 12, 24))?.daysLeft == 100)
        #expect(flower(startedOn: new, on: Support.day(2_027, 4, 3))?.daysLeft == 0)
        #expect(flower(startedOn: new, on: Support.day(2_027, 4, 4))?.subject == .daysTogether(200))
        #expect(flower(on: Support.day(2_027, 4, 4)) == nil)
    }
}
