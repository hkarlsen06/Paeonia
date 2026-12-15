import Foundation
import Testing
@testable import PaeoniaApp

/// The Us tab visit card runs visits that overlap or follow on the next day into one stretch.
struct HomeVisitCardStateTests {
    private static let today = LockScreenCalendarDate(year: 2_026, month: 11, day: 10)
    private static let bergen = MemoryPlace(
        name: "Bryggen", latitude: 60.397, longitude: 5.324, city: "Bergen", countryCode: "NO"
    )
    private static let oslo = MemoryPlace(
        name: "Aker Brygge", latitude: 59.91, longitude: 10.73, city: "Oslo", countryCode: "NO"
    )

    private static func visit(_ start: String, _ end: String, _ place: MemoryPlace? = nil) -> Visit {
        Visit(id: UUID(), startDate: start, endDate: end, place: place)
    }

    private static func card(_ visits: [Visit], nearby: Bool = false, movedVisitID: UUID? = nil) -> HomeVisitCardState {
        HomeVisitCardState(
            visits: CoupleVisits(visits: visits),
            on: today,
            nearby: nearby,
            promptReturnDay: nil,
            movedVisitID: movedVisitID
        )
    }

    @Test func backToBackAndOverlappingVisitsEndOnTheLastDayOfTheStretch() {
        let state = Self.card([
            Self.visit("2026-11-08", "2026-11-11", Self.bergen),
            Self.visit("2026-11-10", "2026-11-12", Self.oslo),
            Self.visit("2026-11-13", "2026-11-15"),
        ])
        #expect(state == .together(until: LockScreenCalendarDate(year: 2_026, month: 11, day: 15), place: Self.oslo))
    }

    @Test func aDayApartEndsTheStretch() {
        let state = Self.card([
            Self.visit("2026-11-09", "2026-11-11", Self.bergen),
            Self.visit("2026-11-13", "2026-11-15", Self.oslo),
        ])
        #expect(state == .together(until: LockScreenCalendarDate(year: 2_026, month: 11, day: 11), place: Self.bergen))
    }

    @Test func onlyAnUnplannedVisitUsesTheNearbyPrompt() {
        let earlier = Self.visit("2026-11-01", "2026-11-04")
        let current = Self.visit("2026-11-09", "2026-11-10", Self.bergen)
        let upcoming = Self.visit("2026-11-20", "2026-11-22")
        #expect(Self.card([earlier], nearby: true) == .togetherToday)
        #expect(Self.card([earlier]) == .prompt)
        #expect(Self.card([current], nearby: true) == .together(until: Self.today, place: Self.bergen))
        #expect(Self.card([upcoming], nearby: true) == .visit(upcoming))
        #expect(Self.card([upcoming], nearby: true, movedVisitID: upcoming.id) == .movedVisit(upcoming))
    }

    @MainActor @Test func currentVisitStartsTodayAndLeavesThePlaceForTheCoupleToChoose() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        let now = try #require(calendar.date(from: DateComponents(year: 2_026, month: 3, day: 28, hour: 20)))
        let nearby = VisitDraft(visit: nil, startsToday: true, now: now, calendar: calendar)
        #expect(nearby.start == calendar.startOfDay(for: now))
        #expect(nearby.end == calendar.date(byAdding: .day, value: 3, to: nearby.start))
        #expect(nearby.place == nil)
        let normal = VisitDraft(visit: nil, now: now, calendar: calendar)
        #expect(normal.start == calendar.date(byAdding: .day, value: 14, to: nearby.start))
        let planned = Self.visit("2026-11-20", "2026-11-22", Self.bergen)
        let edit = VisitDraft(visit: planned, startsToday: true, now: now, calendar: calendar)
        #expect(edit.start == planned.startDay(calendar: calendar))
        #expect(edit.end == planned.endDay(calendar: calendar))
        #expect(edit.place == Self.bergen)
    }
}
