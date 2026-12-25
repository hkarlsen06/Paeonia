import Foundation
import Testing
@testable import PaeoniaApp

struct CallNightCheckTests {
    private func zone(_ identifier: String) throws -> TimeZone {
        try #require(TimeZone(identifier: identifier))
    }

    /// `hour`:`minute` UTC on `month`/`day` 2026.
    private func utc(month: Int = 11, day: Int = 14, _ hour: Int, _ minute: Int = 0) throws -> Date {
        var components = DateComponents(year: 2_026, month: month, day: day, hour: hour, minute: minute)
        components.timeZone = try zone("UTC")
        return try #require(Calendar(identifier: .gregorian).date(from: components))
    }

    @Test func nightStartsAtTenOnThePartnersClock() throws {
        // Oslo is UTC+1 in November.
        let oslo = try zone("Europe/Oslo")
        #expect(!CallNightCheck.isNight(at: try utc(20, 59), in: oslo))
        #expect(CallNightCheck.isNight(at: try utc(21, 0), in: oslo))
    }

    @Test func nightEndsAtSevenOnThePartnersClock() throws {
        let oslo = try zone("Europe/Oslo")
        #expect(CallNightCheck.isNight(at: try utc(5, 59), in: oslo))
        #expect(!CallNightCheck.isNight(at: try utc(6, 0), in: oslo))
    }

    @Test func usesThePartnersTimeZoneAndNotTheCallers() throws {
        // 14:00 in Oslo is 22:00 in Tokyo.
        let afternoonInOslo = try utc(13)
        #expect(!CallNightCheck.isNight(at: afternoonInOslo, in: try zone("Europe/Oslo")))
        #expect(CallNightCheck.isNight(at: afternoonInOslo, in: try zone("Asia/Tokyo")))
    }

    @Test func followsDaylightSavingTime() throws {
        // 05:30 UTC on 29 March 2026 is 07:30 in Oslo once the clocks have gone forward.
        let oslo = try zone("Europe/Oslo")
        #expect(!CallNightCheck.isNight(at: try utc(month: 3, day: 29, 5, 30), in: oslo))
        // The day before, the same moment is 06:30, still night.
        #expect(CallNightCheck.isNight(at: try utc(month: 3, day: 28, 5, 30), in: oslo))
    }

    @Test func theNextSharedDaytimeIsWhenThePartnersMorningStarts() throws {
        // 23:00 in Oslo is 07:00 in Tokyo. At 22:30 Oslo time Robin in Tokyo is still asleep, and
        // the shared day starts when Tokyo's does, at 07:00 there.
        let oslo = try zone("Europe/Oslo")
        let tokyo = try zone("Asia/Tokyo")
        let next = CallNightCheck.nextSharedDaytime(after: try utc(21, 30), mine: oslo, partner: tokyo)
        // Tokyo's 07:00 is 22:00 UTC, 23:00 in Oslo, which is night in Oslo. Oslo's own 07:00 is
        // 06:00 UTC, 15:00 in Tokyo, which both share.
        #expect(next == (try utc(day: 15, 6)))
    }

    @Test func theNextSharedDaytimeWaitsForThePartnerWhenTheCallerIsAwake() throws {
        // 06:00 in New York is night there, and 12:00 in Oslo. New York's day starts at 12:00 UTC.
        let oslo = try zone("Europe/Oslo")
        let newYork = try zone("America/New_York")
        let next = CallNightCheck.nextSharedDaytime(after: try utc(11), mine: oslo, partner: newYork)
        #expect(next == (try utc(12)))
    }

    @Test func aMomentInTheSharedDaytimeIsItsOwnAnswer() throws {
        let oslo = try zone("Europe/Oslo")
        let moment = try utc(12)
        #expect(CallNightCheck.nextSharedDaytime(after: moment, mine: oslo, partner: oslo) == moment)
    }

    @Test func theNextSharedDaytimeFollowsDaylightSavingTime() throws {
        // On 29 March 2026 Oslo's clocks go forward at 01:00 UTC, so its 07:00 is 05:00 UTC, an hour
        // earlier than the day before. London goes forward too, and its 07:00 is 06:00 UTC.
        let oslo = try zone("Europe/Oslo")
        let london = try zone("Europe/London")
        let next = CallNightCheck.nextSharedDaytime(after: try utc(month: 3, day: 29, 0), mine: oslo, partner: london)
        #expect(next == (try utc(month: 3, day: 29, 6)))
    }

    /// The night question must not hold a call back while a weak network reads the partner's time zone.
    @MainActor
    @Test func theWaitForTheTimeZoneEndsWhileTheReadIsStillRunning() async {
        let read = Task { _ = try? await Task.sleep(for: .seconds(60)) }
        defer { read.cancel() }
        let start = ContinuousClock.now
        await CallEngine.wait(for: read, atMost: .milliseconds(10))
        #expect(ContinuousClock.now - start < .seconds(30))
    }
}
