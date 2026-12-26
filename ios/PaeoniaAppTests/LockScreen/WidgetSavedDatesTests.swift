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
        for snapshot in shown(after: 86_399) { #expect(snapshot.battery != nil && snapshot.knowsDates) }
        for snapshot in shown(after: 86_400) + shown(after: 14 * 86_400 - 1) {
            #expect(snapshot.battery == nil)
            #expect(snapshot.dates == saved.dates)
            #expect(snapshot.startedOn == saved.startedOn)
            // The partner may have added one since, so nobody can say any longer that something is missing.
            #expect(!snapshot.knowsDates)
        }
        for snapshot in shown(after: 14 * 86_400) {
            #expect(snapshot == fixture.cache.forExtension.snapshot)
        }
    }

    /// The widget can't learn that the partner has added a first date.
    @Test func thereAreNoneLastsOnlyADay() {
        let fixture = WidgetDetailsFixture()
        let now = fixture.now
        let none = fixture.saved(birthdays: 0)
        let start = fixture.cache.merging(nil, none, owner: fixture.owner, now: now).snapshot
        func knows(after seconds: TimeInterval) -> [Bool] {
            let moment = now.addingTimeInterval(seconds)
            return [
                fixture.cache.merging(nil, none, owner: fixture.owner, now: moment).snapshot.knowsDates,
                start.redactingExpiredDetails(at: moment).knowsDates,
            ]
        }
        #expect(knows(after: 0) == [true, true])
        #expect(knows(after: 86_399) == [true, true])
        #expect(knows(after: 86_400) == [false, false])
        #expect(knows(after: 10 * 86_400) == [false, false])
        // Drawn in advance, so the text changes on time without a reload.
        let entries = LockScreenTimeline.entryDates(for: start, now: now, calendar: .current)
        #expect(entries.contains(now.addingTimeInterval(86_400)))
    }

    /// The couple has one countdown this phone can't open, and deletes the other one.
    @Test func aDeletedDateGoesAlsoWhenAnotherCannotBeOpened() throws {
        let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let fixture = WidgetDetailsFixture()
        func shown(afterSaving birthdays: Int) throws -> LockScreenSnapshot {
            var details = fixture.make(birthdays: birthdays, knowsDates: true)
            details.hasUnopenedDates = true
            WidgetDetailsPublisher.store(details, dates: WidgetDetailsPublisher.savedDates(details), in: container)
            let saved = try #require(WidgetSavedDates.load(in: container))
            return fixture.cache.merging(details, saved, owner: fixture.owner, now: fixture.now).snapshot
        }
        #expect(try shown(afterSaving: 1).dates.birthdays.count == 1)
        let after = try shown(afterSaving: 0)
        #expect(after.dates.isEmpty)
        #expect(!after.knowsDates)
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

    @Test func aTimelineCountsEveryDayUntilItDropsTheDatesAndAsksTheServerAsEarlyAsBefore() throws {
        let fixture = WidgetDetailsFixture()
        let calendar = LockScreenTestSupport.calendar("Europe/Oslo")
        func reload(_ snapshot: LockScreenSnapshot, now: Date) -> Date {
            let entries = LockScreenTimeline.entryDates(for: snapshot, now: now, calendar: calendar)
            return LockScreenTimeline.reloadDate(for: snapshot, entryDates: entries, now: now, calendar: calendar)
        }
        for daysIn in [0.0, 5, 10, 13.5] {
            let now = fixture.now.addingTimeInterval(daysIn * 86_400)
            let snapshot = fixture.cache.merging(nil, fixture.saved(), owner: fixture.owner, now: now).snapshot
            let limit = try #require(snapshot.datesExpireAt)
            let entries = LockScreenTimeline.entryDates(for: snapshot, now: now, calendar: calendar)
            // If iOS never reloads it, the widget still shows the right day at any moment until the limit.
            for moment in stride(from: now, to: limit, by: 3_600) {
                let entry = try #require(entries.last { $0 <= moment })
                #expect(calendar.isDate(entry, inSameDayAs: moment))
            }
            #expect(entries.contains(limit))
            #expect(snapshot.redactingExpiredDetails(at: limit).dates.isEmpty)
            // The same reload as a widget with no dates at all.
            #expect(reload(snapshot, now: now) == reload(fixture.cache.forExtension.snapshot, now: now))
        }
    }

    /// Day 10, when 1.0.2 would long have stopped.
    @Test func onDayTenTheDatesStillGoTheMomentTheyMust() throws {
        let fixture = WidgetDetailsFixture()
        let later = fixture.now.addingTimeInterval(10 * 86_400)
        let saved = fixture.saved()
        func shows(_ cache: LockScreenCache, owner: UUID) -> Bool {
            let snapshot = cache.merging(nil, saved, owner: owner, now: later).snapshot
            return !snapshot.dates.isEmpty || snapshot.startedOn != nil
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

    /// 1.0.2 has no file for the dates alone. An update can arrive at night, and then the first write is
    /// on a locked phone.
    @Test(arguments: [
        // The location is off, minutes since the last save, whether the file stays.
        (true, 59.0, false), (true, 61, true), (false, 59, true),
    ])
    func theOnlyCopyOfTheDatesGoesOnlyWhileItCanShowALocationThatIsOff(
        _ isLocationOff: Bool, minutes: Double, stays: Bool
    ) throws {
        let container = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer {
            try? WidgetProjectionKeychain.previews(in: container).remove()
            try? FileManager.default.removeItem(at: container)
        }
        let fixture = WidgetDetailsFixture()
        WidgetDetailsPublisher.store(fixture.make(birthdays: 1), dates: nil, in: container)
        let old = try #require(WidgetPrivateDetails.load(in: container))
        try FileManager.default.setAttributes(
            [.modificationDate: Date(timeIntervalSinceNow: -minutes * 60)],
            ofItemAtPath: container.appending(path: WidgetPrivateDetails.path).path
        )
        WidgetDetailsPublisher.store(
            fixture.make(birthdays: 0, knowsDates: true, isLocationOff: isLocationOff),
            dates: fixture.saved(birthdays: 0), in: container,
            write: { _, _, _ in throw CocoaError(.fileWriteNoPermission) }
        )
        #expect(WidgetPrivateDetails.load(in: container) == (stays ? old : nil))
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
        let weather = LockScreenSnapshot.Weather(
            temperatureC: 4, condition: "snow", symbol: "cloud.snow", isDaylight: true, reportedAt: fixture.now
        )
        let couple = UUID()
        try SavedPartnerWeather(ownerID: fixture.owner, coupleID: couple, weather: weather).store(in: container)
        func savedWeather(owner: UUID, after hours: Double) -> LockScreenSnapshot.Weather? {
            let later = fixture.now.addingTimeInterval(hours * 3_600)
            return SavedPartnerWeather.load(in: container, owner: owner, couple: couple, now: later)
        }
        #expect(savedWeather(owner: fixture.owner, after: 2.9) == weather)
        #expect(savedWeather(owner: fixture.owner, after: 3.1) == nil && savedWeather(owner: UUID(), after: 0) == nil)
        #expect(WidgetSavedDates.load(in: container) == saved)
        #expect(WidgetPrivateDetails.load(in: container) != nil)
        if widgetRemoves {
            // The widget learns that nobody is signed in, there is no active couple, or access was denied.
            LockScreenCache.removeFiles(in: container)
        } else {
            // The app signs out, leaves the relationship or finds another account.
            _ = WidgetPreviewFiles.removeWidgetVisibleFiles(in: container, fileManager: .default)
        }
        for path in [WidgetPrivateDetails.path, WidgetSavedDates.path, SavedPartnerWeather.path] {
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

    func saved(birthdays: Int = 1) -> WidgetSavedDates {
        WidgetSavedDates(
            ownerID: owner, coupleID: couple, savedAt: now, startedOn: LockScreenTestSupport.day(2_024, 2, 29),
            dates: make(birthdays: birthdays).dates, hasUnopenedDates: false
        )
    }

    func merge(_ details: WidgetPrivateDetails, at moment: Date) -> LockScreenSnapshot {
        details.merged(into: cache, owner: owner, now: moment).snapshot
    }
}
