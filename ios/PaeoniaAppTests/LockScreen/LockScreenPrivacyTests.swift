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
        snapshot.partner = .init(name: marker, usesNickname: true, timeZoneID: marker)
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
        snapshot.partner = .init(name: "PRIVATE-WIDGET-NAME", usesNickname: true, timeZoneID: "UTC")
        let details = WidgetPrivateDetails(
            ownerID: owner, coupleID: couple, epochID: UUID(), updatedAt: now, startedOn: date,
            dates: .init(countdowns: [], birthdays: [.init(isMine: false, birthday: date)]),
            distance: .init(meters: 124, asOf: now), timeZoneID: "Europe/Oslo", locationUpdatedAt: now
        )
        var cache = LockScreenCache(fetchedAt: now, snapshot: snapshot)
        let result = details.merged(into: cache, owner: owner, now: now).snapshot
        #expect(result.partner?.name == nil)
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
}
