import Foundation
import Testing
@testable import PaeoniaApp

/// Which evening a hidden letter arrives, and what the visit card on Us says about it.
struct GoodbyeNotesTests {
    private static let saturday = LockScreenCalendarDate(year: 2_027, month: 3, day: 27)
    /// The day the clocks go forward in Oslo.
    private static let sunday = LockScreenCalendarDate(year: 2_027, month: 3, day: 28)
    private static let tuesday = LockScreenCalendarDate(year: 2_027, month: 3, day: 30)

    private let visitID = UUID()
    private var goodbye: LetterGoodbye { LetterGoodbye(day: Self.sunday, visitIDs: [visitID]) }

    private func oslo() throws -> Calendar { try calendar("Europe/Oslo") }

    private func calendar(_ zone: String) throws -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: zone))
        return calendar
    }

    private func date(_ day: Int, _ hour: Int, _ minute: Int = 0, in zone: String = "Europe/Oslo") throws -> Date {
        let parts = DateComponents(year: 2_027, month: 3, day: day, hour: hour, minute: minute)
        return try #require(try calendar(zone).date(from: parts))
    }

    private func visits(through end: String = "2027-03-28") -> CoupleVisits {
        CoupleVisits(visits: [Visit(id: visitID, startDate: "2027-03-26", endDate: end)])
    }

    private func line(
        _ visits: CoupleVisits, isNearby: Bool = false, notes: GoodbyeNotes = GoodbyeNotes(),
        letter: Letter? = nil, now: Date
    ) throws -> HomeGoodbyeLine? {
        HomeGoodbyeLine(
            visits: visits, isNearby: isNearby, notes: notes,
            letter: { id in letter.flatMap { $0.id == id ? $0 : nil } }, now: now, calendar: try oslo()
        )
    }

    // MARK: The evening

    @Test func itArrivesOnTheEveningTheyPartAlsoWhenTheClocksChange() throws {
        #expect(goodbye.evening(after: try date(26, 12), calendar: try oslo()) == (try date(28, 21, 15)))
    }

    @Test func lateOnTheLastDayItWaitsForTheNextEvening() throws {
        #expect(goodbye.evening(after: try date(28, 18), calendar: try oslo()) == (try date(28, 21, 15)))
        #expect(goodbye.evening(after: try date(28, 19), calendar: try oslo()) == (try date(29, 21, 15)))
    }

    /// 21:15 here while that is the same evening where the partner lives. Otherwise the first 21:15
    /// there after it, also when they live west of the author, and when it is the next day here.
    @Test(arguments: [
        ("Europe/London", "Europe/Helsinki", 28, 21), ("Europe/Oslo", "Europe/Paris", 28, 21),
        ("Europe/Oslo", "Europe/London", 28, 22), ("Europe/Oslo", "America/New_York", 29, 3),
        ("Europe/Oslo", "Asia/Tokyo", 29, 14), ("Europe/Oslo", "Pacific/Auckland", 29, 10),
    ])
    func aKnownTimeZoneMakesItThePartnersFirstEvening(_ here: String, _ there: String, _ day: Int, _ hour: Int) throws {
        let partnerZone = try #require(TimeZone(identifier: there))
        let evening = goodbye.evening(
            after: try date(26, 12, in: here), partnerZone: partnerZone, calendar: try calendar(here)
        )
        #expect(evening == (try date(day, hour, 15, in: here)))
    }

    /// Johannesburg has no summer time, so its clocks match Oslo's only from spring to autumn. The
    /// page tells the time by the author's own clock while they do.
    @Test(arguments: [(1, false), (7, true)])
    func aPartnerCanHaveTheSameClockForPartOfTheYear(month: Int, isSame: Bool) throws {
        let johannesburg = try #require(TimeZone(identifier: "Africa/Johannesburg"))
        let day = try #require(try oslo().date(from: DateComponents(year: 2_027, month: month, day: 3)))
        #expect(day.hasSameClock(in: johannesburg, as: try oslo().timeZone) == isSame)
    }

    /// Los Angeles is eight or nine hours behind Oslo. "Tomorrow" is told only while both have the same date.
    @Test(arguments: [
        // Saturday noon in Oslo is Saturday morning there, and Sunday noon is Sunday morning.
        (oslo(27, 12), angeles(28, 21), GoodbyeDay.tomorrow),
        (oslo(28, 12), angeles(28, 21), .tonight), (oslo(28, 12), angeles(28, 15), .laterToday),
        // Sunday at 8 in Oslo is still Saturday there, so neither Sunday nor Monday is "tomorrow".
        (oslo(28, 8), angeles(28, 21), .weekday), (oslo(28, 8), angeles(29, 21), .weekday),
        (oslo(28, 8), angeles(27, 23), .weekday),
        // The other way around, Saturday evening there is Sunday morning in Oslo.
        (angeles(27, 20), oslo(28, 21), .weekday),
        // Friday is six days after Saturday. The Saturday after has the same name as today.
        (oslo(27, 12), oslo(33, 21), .weekday), (oslo(27, 12), oslo(34, 21), .date),
        (angeles(27, 20), oslo(34, 21), .date),
    ])
    func theDayIsNamedByTheirClock(_ now: Clock, _ arrival: Clock, _ expected: GoodbyeDay) throws {
        let named = GoodbyeDay(
            of: try date(arrival.day, arrival.hour, 15, in: arrival.zone),
            from: try date(now.day, now.hour, in: now.zone),
            in: try #require(TimeZone(identifier: arrival.zone)), here: try #require(TimeZone(identifier: now.zone))
        )
        #expect(named == expected)
    }

    struct Clock: Sendable {
        let zone: String
        let day: Int
        let hour: Int
    }

    private static func oslo(_ day: Int, _ hour: Int) -> Clock { Clock(zone: "Europe/Oslo", day: day, hour: hour) }
    private static func angeles(_ day: Int, _ hour: Int) -> Clock {
        Clock(zone: "America/Los_Angeles", day: day, hour: hour)
    }

    // MARK: A time that was set before the visit got longer

    /// The server moves a hidden letter by the same rule, and `letters.goodbye.test.ts` has the same
    /// times. The visit ended on Sunday 28 March and now ends on `end`.
    @Test(arguments: [
        // 21:15 on the last day, on their own clock and on the partner's.
        Moved(asked: Time(28, 21, 15), end: 30, arrives: Time(30, 21, 15)),
        Moved(asked: Time(28, 21, 15, "America/New_York"), end: 30, arrives: Time(30, 21, 15, "America/New_York")),
        Moved(asked: Time(29, 21, 15, "Pacific/Auckland"), end: 30, arrives: Time(31, 21, 15, "Pacific/Auckland")),
        // Picked for the last day, and for after it.
        Moved(asked: Time(28, 14), end: 30, arrives: Time(30, 14)),
        Moved(asked: Time(28, 20), end: 30, arrives: Time(30, 20)),
        Moved(asked: Time(30, 10), end: 29, arrives: Time(30, 10)),
        Moved(asked: Time(30, 10), end: 30, arrives: Time(31, 10)),
        Moved(asked: Time(29, 21, 15), end: 29, arrives: Time(29, 21, 15)),
        // A visit that ends sooner.
        Moved(asked: Time(28, 21, 15), end: 27, arrives: Time(28, 21, 15)),
    ])
    func aSetTimeMovesOnlyWhenTheyWouldStillBeTogether(_ moved: Moved) throws {
        let lastDay = LockScreenCalendarDate(year: 2_027, month: 3, day: moved.end)
        let arrives = LetterGoodbye(day: lastDay, visitIDs: [visitID]).arrival(
            asked: try date(moved.asked), before: goodbye,
            zone: try #require(TimeZone(identifier: moved.asked.zone)), calendar: try oslo()
        )
        #expect(arrives == (try date(moved.arrives)))
    }

    struct Moved: Sendable {
        let asked: Time
        let end: Int
        let arrives: Time
    }

    /// A time in March 2027.
    struct Time: Sendable {
        let day: Int
        let hour: Int
        let minute: Int
        let zone: String

        init(_ day: Int, _ hour: Int, _ minute: Int = 0, _ zone: String = "Europe/Oslo") {
            self.day = day
            self.hour = hour
            self.minute = minute
            self.zone = zone
        }
    }

    private func date(_ time: Time) throws -> Date { try date(time.day, time.hour, time.minute, in: time.zone) }

    // MARK: The partner's time zone

    @Test func theLastZoneTheyHadApartIsKeptThroughAPauseAndGoesWhenSharingStops() {
        var notes = GoodbyeNotes()
        notes.followPartnerZone("Asia/Tokyo", sharesLocation: nil, isApart: true)
        #expect(notes.partnerZoneID == nil)
        notes.followPartnerZone("America/New_York", sharesLocation: true, isApart: true)
        // Together, their phone says the author's own zone. A pause hides the clock.
        notes.followPartnerZone("Europe/Oslo", sharesLocation: true, isApart: false)
        notes.followPartnerZone(nil, sharesLocation: true, isApart: true)
        notes.followPartnerZone(nil, sharesLocation: nil, isApart: true)
        #expect(notes.partnerZoneID == "America/New_York")
        notes.followPartnerZone(nil, sharesLocation: false, isApart: true)
        #expect(notes.partnerZoneID == nil)
    }

    // MARK: The row on Us

    @Test func theOfferStandsDuringTheVisitUntilItIsClosedOrTooLate() throws {
        #expect(try line(visits(), now: try date(25, 23, 59)) == nil)
        #expect(try line(visits(), now: try date(26, 0, 1)) == .offer(goodbye))
        // A letter would come the evening after they part.
        #expect(try line(visits(), now: try date(28, 18, 14)) == .offer(goodbye))
        #expect(try line(visits(), now: try date(28, 18, 15)) == nil)
        #expect(try line(visits(through: "2028-04-01"), now: try date(26, 12)) == nil)

        let notes = GoodbyeNotes(closedVisitIDs: [visitID])
        #expect(try line(visits(), notes: notes, now: try date(27, 12)) == nil)
        let next = CoupleVisits(visits: [Visit(id: UUID(), startDate: "2027-03-27", endDate: "2027-03-28")])
        #expect(try line(next, notes: notes, now: try date(27, 12)) != nil)
    }

    /// They sit beside each other during the visit, so a row would give the letter away.
    @Test func usSaysNothingAboutTheLetterUntilTheVisitIsOver() throws {
        let arrives = try date(29, 21, 15)
        let letter = Letter(
            id: UUID(), authorUserID: UUID(), recipientUserID: UUID(), templateKey: .missYou, body: "Hi",
            mediaAssetID: nil, deliveryKind: .at, deliverAt: arrives, state: .sealed, deliveredAt: nil,
            openedAt: nil, createdAt: nil
        )
        var notes = GoodbyeNotes()
        notes.follow(GoodbyeLetter(letterID: letter.id, goodbye: goodbye))
        for now in [try date(26, 12), try date(28, 0, 1), try date(28, 23, 59)] {
            #expect(try line(visits(), notes: notes, letter: letter, now: now) == nil)
        }
        // The visit got longer, or they stayed in the same place a day more.
        #expect(try line(visits(through: "2027-03-29"), notes: notes, letter: letter, now: try date(29, 9)) == nil)
        #expect(try line(visits(), isNearby: true, notes: notes, letter: letter, now: try date(29, 9)) == nil)

        let waits = HomeGoodbyeLine.waits(letter, arrives: arrives)
        // It was moved to later in the week, or is their next meeting now. Us was silent here until 26
        // December 2026. That changed on purpose: the visit is another meeting now, so this one is over.
        for (start, end) in [("2027-03-30", "2027-03-31"), ("2027-06-11", "2027-06-14")] {
            let moved = CoupleVisits(visits: [Visit(id: visitID, startDate: start, endDate: end)])
            #expect(try line(moved, notes: notes, letter: letter, now: try date(28, 23, 59)) == nil)
            #expect(try line(moved, notes: notes, letter: letter, now: try date(29, 9)) == waits)
        }
        #expect(try line(visits(), notes: notes, letter: letter, now: try date(29, 9)) == waits)
        #expect(try line(CoupleVisits(), notes: notes, letter: letter, now: try date(29, 9)) != nil)
        #expect(try line(visits(), notes: notes, letter: letter, now: arrives) == nil)
    }

    // MARK: A visit that changes

    @Test func theLetterFollowsAVisitThatMovesAndTheNextOneWhenItIsOver() {
        #expect(visits().renewed(goodbye, today: Self.saturday) == nil)
        #expect(CoupleVisits().renewed(goodbye, today: Self.saturday) == nil)
        #expect(
            visits(through: "2027-03-30").renewed(goodbye, today: Self.saturday)
                == LetterGoodbye(day: Self.tuesday, visitIDs: [visitID])
        )
        // One right after it is the same stay, and one a day later is not.
        let next = Visit(id: UUID(), startDate: "2027-03-29", endDate: "2027-03-30")
        var both = visits()
        both.visits.append(next)
        #expect(
            both.renewed(goodbye, today: Self.saturday)
                == LetterGoodbye(day: Self.tuesday, visitIDs: [visitID, next.id])
        )
        both.visits[1].startDate = "2027-03-30"
        #expect(both.renewed(goodbye, today: Self.saturday) == nil)
        #expect(
            both.renewed(goodbye, today: Self.tuesday) == LetterGoodbye(day: Self.tuesday, visitIDs: [next.id])
        )
    }

    /// On Sunday afternoon either partner edits the visit into the next one, 11 to 14 June. The letter
    /// stays where it is, also when the visit that moved began the day after. `letters.goodbye.test.ts`
    /// has the same dates.
    @Test func theLetterDoesNotFollowAVisitThatBecameAnotherMeeting() {
        var edited = visits()
        edited.visits[0].startDate = "2027-06-11"
        edited.visits[0].endDate = "2027-06-14"
        #expect(edited.renewed(goodbye, today: Self.sunday) == nil)

        let next = Visit(id: UUID(), startDate: "2027-06-11", endDate: "2027-06-14")
        var both = visits()
        both.visits.append(next)
        let whole = LetterGoodbye(day: Self.sunday, visitIDs: [visitID, next.id])
        #expect(both.renewed(whole, today: Self.sunday) == goodbye)
    }
}
