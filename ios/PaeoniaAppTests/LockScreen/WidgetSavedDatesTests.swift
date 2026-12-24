import Foundation
import Testing
@testable import PaeoniaApp

/// How long the widgets may show the couple's dates, and what takes them away before that.
struct WidgetSavedDatesTests {
    @Test func theDatesStayForTwoWeeksAndTheRestKeepsItsShorterTime() throws {
        let fixture = WidgetDetailsFixture()
        let now = fixture.now
        let saved = fixture.saved()
        let details = fixture.make(birthdays: 1, knowsDates: true, isLocationOff: false)
        let start = fixture.cache.merging(details, saved, owner: fixture.owner, now: now).snapshot
        let limit = now.addingTimeInterval(14 * 86_400)
        #expect(start.datesExpireAt == limit)

        // Read again later, and drawn in advance at the start. Both must drop the same things.
        func shown(after seconds: TimeInterval) -> [LockScreenSnapshot] {
            let moment = now.addingTimeInterval(seconds)
            return [
                fixture.cache.merging(details, saved, owner: fixture.owner, now: moment).snapshot,
                start.redactingExpiredDetails(at: moment),
            ]
        }
        for snapshot in shown(after: 3_599) {
            #expect(snapshot.distance != nil && snapshot.weather != nil && snapshot.partner?.timeZoneID != nil)
        }
        for snapshot in shown(after: 3_600) {
            #expect(snapshot.distance == nil && snapshot.weather == nil && snapshot.partner == nil)
            #expect(snapshot.battery != nil)
        }
        for snapshot in shown(after: 86_399) { #expect(snapshot.battery != nil) }
        for snapshot in shown(after: 86_400) + shown(after: 14 * 86_400 - 1) {
            #expect(snapshot.battery == nil)
            #expect(snapshot.dates == saved.dates)
            #expect(snapshot.startedOn == saved.startedOn)
            #expect(snapshot.knowsDates)
        }
        for snapshot in shown(after: 14 * 86_400) {
            #expect(snapshot == fixture.cache.forExtension.snapshot)
        }
    }

    @Test func aFileFrom102KeepsTheDatesForADay() {
        let fixture = WidgetDetailsFixture()
        let old = fixture.make(birthdays: 1)
        func dates(after seconds: TimeInterval) -> LockScreenSnapshot.Dates {
            fixture.cache.merging(old, nil, owner: fixture.owner, now: fixture.now.addingTimeInterval(seconds))
                .snapshot.dates
        }
        #expect(dates(after: 86_399) == old.dates)
        #expect(dates(after: 86_400).isEmpty)
        #expect(fixture.merge(old, at: fixture.now).datesExpireAt == fixture.now.addingTimeInterval(86_400))
    }

    @Test func aTimelineDropsTheDatesInTimeAndAsksTheServerAsEarlyAsBefore() throws {
        let fixture = WidgetDetailsFixture()
        let now = fixture.now
        let calendar = LockScreenTestSupport.calendar("Europe/Oslo")
        let long = fixture.cache.merging(nil, fixture.saved(), owner: fixture.owner, now: now).snapshot
        let short = fixture.cache.forExtension.snapshot
        let limit = try #require(long.datesExpireAt)
        let entries = LockScreenTimeline.entryDates(for: long, now: now, calendar: calendar)
        let before = LockScreenTimeline.entryDates(for: short, now: now, calendar: calendar)
        // The limit comes after the seventh midnight, and nothing else changes.
        #expect(entries == before + [limit])
        #expect(long.redactingExpiredDetails(at: limit).dates.isEmpty)
        #expect(!long.redactingExpiredDetails(at: limit).knowsDates)
        #expect(LockScreenTimeline.reloadDate(for: long, entryDates: entries, now: now) == before.last)
        #expect(LockScreenTimeline.reloadDate(for: short, entryDates: before, now: now) == before.last)

        // Ten days in, the limit falls between two midnights.
        let later = now.addingTimeInterval(10 * 86_400)
        let last = fixture.cache.merging(nil, fixture.saved(), owner: fixture.owner, now: later).snapshot
        let plan = LockScreenTimeline.entryDates(for: last, now: later, calendar: calendar)
        #expect(plan.contains(limit))
        #expect(plan.last != limit)
        #expect(LockScreenTimeline.reloadDate(for: last, entryDates: plan, now: later) == plan.last)
    }

    /// Day 10, when 1.0.2 would long have stopped.
    @Test func onDayTenTheDatesStillGoTheMomentTheyMust() throws {
        let fixture = WidgetDetailsFixture()
        let later = fixture.now.addingTimeInterval(10 * 86_400)
        let saved = fixture.saved()
        func shows(_ cache: LockScreenCache, owner: UUID) -> Bool {
            let snapshot = cache.merging(nil, saved, owner: owner, now: later).snapshot
            return snapshot.knowsDates || !snapshot.dates.isEmpty || snapshot.startedOn != nil
        }
        #expect(shows(fixture.cache, owner: fixture.owner))
        // Another account, another couple and no couple.
        #expect(!shows(fixture.cache, owner: UUID()))
        var cache = fixture.cache
        cache.snapshot.coupleID = UUID()
        #expect(!shows(cache, owner: fixture.owner))
        cache.snapshot.coupleID = nil
        #expect(!shows(cache, owner: fixture.owner))
    }

    @Test(arguments: [true, false])
    func everyRemovalTakesTheDatesToo(_ widgetRemoves: Bool) throws {
        let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let fixture = WidgetDetailsFixture()
        let saved = fixture.saved()
        WidgetDetailsPublisher.store(fixture.make(birthdays: 1), dates: saved, in: container)
        #expect(WidgetSavedDates.load(in: container) == saved)
        #expect(WidgetPrivateDetails.load(in: container) != nil)
        if widgetRemoves {
            // The widget learns that nobody is signed in, there is no active couple, or access was denied.
            LockScreenCache.removeFiles(in: container)
        } else {
            // The app signs out, leaves the relationship or finds another account.
            _ = WidgetPreviewFiles.removeWidgetVisibleFiles(in: container, fileManager: .default)
        }
        for path in [WidgetPrivateDetails.path, WidgetSavedDates.path] {
            #expect(!FileManager.default.fileExists(atPath: container.appending(path: path).path))
        }
        #expect(WidgetSavedDates.load(in: container) == nil)
    }
}

/// One couple's details, all written `now`.
struct WidgetDetailsFixture {
    let now = Date()
    let owner = UUID()
    let couple = UUID()

    var cache: LockScreenCache {
        var snapshot = LockScreenTestSupport.snapshot()
        snapshot.coupleID = couple
        return LockScreenCache(fetchedAt: now, snapshot: snapshot)
    }

    func make(
        birthdays: Int = 0, knowsDates: Bool? = nil, isLocationOff: Bool? = nil
    ) -> WidgetPrivateDetails {
        let birthday = LockScreenSnapshot.Birthday(isMine: false, birthday: LockScreenTestSupport.day(1_999, 5, 2))
        return WidgetPrivateDetails(
            ownerID: owner, coupleID: couple, epochID: UUID(), updatedAt: now,
            dates: .init(countdowns: [], birthdays: Array(repeating: birthday, count: birthdays)),
            battery: .init(level: 50, charging: false, reportedAt: now), distance: .init(meters: 12, asOf: now),
            weather: .init(
                temperatureC: 4, condition: "cloudy", symbol: "cloud", isDaylight: true, reportedAt: now
            ),
            timeZoneID: "Europe/Oslo", locationUpdatedAt: now, knowsDates: knowsDates, isLocationOff: isLocationOff
        )
    }

    func saved() -> WidgetSavedDates {
        WidgetSavedDates(
            ownerID: owner, coupleID: couple, savedAt: now, startedOn: LockScreenTestSupport.day(2_024, 2, 29),
            dates: make(birthdays: 1).dates
        )
    }

    func merge(_ details: WidgetPrivateDetails, at moment: Date) -> LockScreenSnapshot {
        details.merged(into: cache, owner: owner, now: moment).snapshot
    }
}
