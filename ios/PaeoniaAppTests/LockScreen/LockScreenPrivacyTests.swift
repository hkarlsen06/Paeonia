import Foundation
import Testing
@testable import PaeoniaApp

struct LockScreenPrivacyTests {
    @Test func theExtensionNeverReusesNamesOrLocationAndStillReportsProgress() throws {
        let marker = "PRIVATE-LOCK-SCREEN-263"
        let now = Date()
        let date = LockScreenTestSupport.day(2_026, 12, 1)
        var snapshot = LockScreenTestSupport.snapshot(
            streak: .init(currentCount: 8, meActiveToday: true, partnerActiveToday: false),
            question: .init(meAnswered: true, partnerAnswered: false),
            battery: .init(level: 76, charging: true, reportedAt: now),
            weather: .init(temperatureC: 28, condition: marker, symbol: marker, isDaylight: true, reportedAt: now)
        )
        snapshot.partner = .init(timeZoneID: marker)
        snapshot.games = .init(myTurnCount: 3, firstMyTurnKind: marker)
        snapshot.startedOn = date
        snapshot.dates = .init(
            countdowns: [.init(id: marker, title: marker, targetDate: date, repeats: nil, createdAt: now)],
            birthdays: [.init(isMine: false, birthday: date)]
        )
        snapshot.distance = .init(meters: 27, asOf: now)
        snapshot.coupleDay = .init(localDate: marker, startsAt: now, endsAt: now)
        let result = LockScreenCache(fetchedAt: now, snapshot: snapshot).forExtension
        #expect(try !JSONEncoder().encode(result).contains(Data(marker.utf8)))
        #expect(result.snapshot.streak == snapshot.streak)
        #expect(result.snapshot.dailyQuestion == snapshot.dailyQuestion)
        #expect(result.snapshot.games.myTurnCount == 3)
        #expect(result.snapshot.startedOn == nil)
        #expect(result.snapshot.distance == nil)
        #expect(result.snapshot.battery == nil)
        #expect(result.snapshot.dates.birthdays.isEmpty)
        #expect(result.forExtension == result)
    }

    @Test func derivedWidgetDetailsExpireAndDoNotCrossAccountOrRelationshipBoundaries() throws {
        let owner = UUID()
        let couple = UUID()
        let date = LockScreenTestSupport.day(2_026, 12, 1)
        let now = Date()
        var snapshot = LockScreenTestSupport.snapshot()
        snapshot.coupleID = couple
        snapshot.partner = .init(timeZoneID: "UTC")
        let details = WidgetPrivateDetails(
            ownerID: owner, coupleID: couple, epochID: UUID(), updatedAt: now, startedOn: date,
            dates: .init(countdowns: [], birthdays: [.init(isMine: false, birthday: date)]),
            distance: .init(meters: 124, asOf: now), timeZoneID: "Europe/Oslo", locationUpdatedAt: now
        )
        var cache = LockScreenCache(fetchedAt: now, snapshot: snapshot)
        let result = details.merged(into: cache, owner: owner, now: now).snapshot
        #expect(result.partner?.timeZoneID == details.timeZoneID)
        #expect(result.distance == details.distance)
        #expect(result.startedOn == details.startedOn)
        #expect(result.dates.birthdays.count == 1)
        let timeline = LockScreenTimeline.entryDates(for: result, now: now, calendar: .current)
        #expect(timeline.contains(now.addingTimeInterval(3_600)))
        #expect(timeline.contains(now.addingTimeInterval(86_400)))
        let entry = result.redactingExpiredDetails(at: now.addingTimeInterval(3_600))
        #expect(entry.distance == nil)
        #expect(entry.partner?.timeZoneID == nil)
        #expect(entry.dates == result.dates)
        #expect(result.redactingExpiredDetails(at: now.addingTimeInterval(86_400)) == cache.forExtension.snapshot)
        #expect(details.merged(into: cache, owner: UUID(), now: now) == cache.forExtension)
        let later = details.merged(into: cache, owner: owner, now: now.addingTimeInterval(3_601))
        #expect(later.snapshot.partner == nil)
        #expect(later.snapshot.startedOn == details.startedOn)
        #expect(later.snapshot.distance == nil)
        let expired = details.merged(into: cache, owner: owner, now: now.addingTimeInterval(86_401))
        #expect(expired == cache.forExtension)
        cache.snapshot.coupleID = UUID()
        #expect(details.merged(into: cache, owner: owner, now: now) == cache.forExtension)
        cache.snapshot.coupleID = nil
        #expect(details.merged(into: cache, owner: owner, now: now) == cache.forExtension)
    }

    @Test func aWidgetAsksForADateOnlyWhileItKnowsThereAreNone() throws {
        let fixture = Details()
        let now = fixture.now
        let none = fixture.make(knowsDates: true)
        let snapshot = fixture.merge(none, at: now)
        #expect(snapshot.dates.isEmpty)
        #expect(snapshot.knowsDates)

        // Drawn in advance, read a day later, and with no file at all.
        #expect(!snapshot.redactingExpiredDetails(at: now.addingTimeInterval(86_400)).knowsDates)
        #expect(!fixture.merge(none, at: now.addingTimeInterval(86_400)).knowsDates)
        #expect(!fixture.cache.forExtension.snapshot.knowsDates)
        // A couple with dates looks the same by then. That is why an empty list alone proves nothing.
        let some = fixture.merge(fixture.make(birthdays: 1, knowsDates: true), at: now)
        #expect(some.dates.birthdays.count == 1)
        #expect(some.redactingExpiredDetails(at: now.addingTimeInterval(86_400))
            == snapshot.redactingExpiredDetails(at: now.addingTimeInterval(86_400)))
        // The lists were never read.
        #expect(!fixture.merge(fixture.make(knowsDates: false), at: now).knowsDates)
        #expect(!fixture.merge(fixture.make(knowsDates: nil), at: now).knowsDates)
    }

    @Test func oldReadingsAreNotUpdatedRatherThanNotShared() {
        let fixture = Details()
        let now = fixture.now
        let hour = now.addingTimeInterval(3_600)
        let day = now.addingTimeInterval(86_400)
        let shared = fixture.merge(fixture.make(isLocationOff: false), at: now)
        #expect(shared.distanceStatus == .together)
        #expect(shared.weatherStatus(at: now) == .current(temperatureC: 4, symbolName: "cloud", condition: "cloudy"))
        #expect(shared.batteryStatus(at: now) == .level(percent: 50, isCharging: false))
        #expect(shared.redactingExpiredDetails(at: hour).distanceStatus == .tooOld)
        #expect(shared.redactingExpiredDetails(at: hour).weatherStatus(at: hour) == .tooOld)
        #expect(shared.redactingExpiredDetails(at: day).batteryStatus(at: day) == .tooOld)

        var off = fixture.make(isLocationOff: true)
        off.locationUpdatedAt = nil
        off.battery = nil
        #expect(fixture.merge(off, at: hour).batteryStatus(at: hour) == .tooOld)
        off.isBatteryOff = true
        let notShared = fixture.merge(off, at: hour)
        #expect(notShared.distanceStatus == .unavailable)
        #expect(notShared.weatherStatus(at: hour) == .notShared)
        #expect(notShared.batteryStatus(at: hour) == .notShared)
        #expect(notShared.redactingExpiredDetails(at: day).distanceStatus == .tooOld)
        #expect(notShared.redactingExpiredDetails(at: day).weatherStatus(at: day) == .tooOld)
        #expect(notShared.redactingExpiredDetails(at: day).batteryStatus(at: day) == .tooOld)
    }

    /// The app and the widget can be updated moments apart, so each version reads the other's file.
    @Test func version102AndThisOneReadEachOthersDetails() throws {
        struct Version102: Codable {
            var ownerID, coupleID, epochID: UUID
            var updatedAt: Date
            var startedOn: LockScreenCalendarDate?
            var dates: LockScreenSnapshot.Dates
            var battery: LockScreenSnapshot.Battery?
            var distance: LockScreenSnapshot.Distance?
            var weather: LockScreenSnapshot.Weather?
            var timeZoneID: String?
            var locationUpdatedAt: Date?
        }
        let fixture = Details()
        let new = fixture.make(birthdays: 1, knowsDates: true, isLocationOff: false)
        let old = try JSONDecoder().decode(Version102.self, from: JSONEncoder().encode(new))
        #expect(old.dates == new.dates)
        #expect(old.updatedAt == new.updatedAt)
        #expect(old.locationUpdatedAt == new.locationUpdatedAt)

        let read = try JSONDecoder().decode(WidgetPrivateDetails.self, from: JSONEncoder().encode(old))
        let snapshot = fixture.merge(read, at: fixture.now)
        #expect(snapshot.dates == new.dates)
        #expect(snapshot.battery == new.battery)
        #expect(snapshot.distance == new.distance)
        #expect(!snapshot.knowsDates)
        #expect(fixture.merge(read, at: fixture.now.addingTimeInterval(86_400)).dates.isEmpty)
    }

    /// One couple's details, all written `now`.
    private struct Details {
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

        func merge(_ details: WidgetPrivateDetails, at moment: Date) -> LockScreenSnapshot {
            details.merged(into: cache, owner: owner, now: moment).snapshot
        }
    }
}
