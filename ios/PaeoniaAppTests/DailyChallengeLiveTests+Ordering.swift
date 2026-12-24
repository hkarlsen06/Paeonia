import Foundation
import Testing
import UIKit
@testable import PaeoniaApp

extension DailyChallengeLiveTests {
    @Test func shuffleResponseThatIsOlderThanALiveResultDoesNotOverwriteIt() async throws {
        // Whole seconds, so the row survives the JSON round trip of the live feed unchanged.
        let endsAt = Date(timeIntervalSince1970: Date().timeIntervalSince1970.rounded() + 3_600)
        let stale = row(dayID: dayID, endsAt: endsAt, partnerAnswered: false)
        let cache = LockedSnapshotCache()
        let clock = DailyChallengeLiveWriteClock()
        let gateway = GatedShuffleGateway(response: stale)
        let service = DailyChallengeService(
            gateway: gateway,
            locale: Locale(identifier: "en_US"),
            cache: cache,
            liveWrites: clock
        )
        let transport = DailyPushTransport()
        let session = SyncSession(userID: user, activeCoupleID: couple)
        let feed = DailyChallengeLiveFeed(cache: cache, liveWrites: clock)
        let live = liveService(transport)
        let feedTask = Task { await feed.run(session: session, live: live) }
        let currentUser = user

        // The shuffle request is in flight when the partner answers.
        let shuffle = Task {
            try await service.shuffleQuestion(
                currentUserID: currentUser,
                operation: dailyFixedClientOperation()
            )
        }
        #expect(await waitUntil { await gateway.hasStarted() })
        let answered = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true, revealed: true)
        await transport.push(wire: try sealed([answered]), to: "daily:get_today_daily_challenge_snapshot")
        #expect(await waitUntil { cache.load(ownerUserID: currentUser) == answered })
        await gateway.open()

        let result = try await shuffle.value
        #expect(result.snapshot.questions.first?.canViewPartnerAnswer == true)
        #expect(cache.load(ownerUserID: user) == answered)
        feedTask.cancel()
        await feedTask.value
    }

    /// The phone asks for the day it knows, and for today once that day is over, nearly over or refused.
    @Test(arguments: [
        (hoursLeft: 5.0, isRefused: false, asksForToday: false),
        (hoursLeft: 5.0, isRefused: true, asksForToday: true),
        (hoursLeft: 0.5, isRefused: false, asksForToday: true),
        (hoursLeft: -1.0, isRefused: false, asksForToday: true),
    ])
    func loadingAsksForTheKnownDayUntilItEnds(hoursLeft: Double, isRefused: Bool, asksForToday: Bool) async throws {
        let known = row(dayID: dayID, endsAt: Date().addingTimeInterval(hoursLeft * 3_600))
        let today = row(dayID: UUID(), endsAt: Date().addingTimeInterval(86_400), partnerAnswered: true)
        let cache = LockedSnapshotCache()
        cache.save(known, ownerUserID: user)
        let service = DailyChallengeService(
            gateway: GatedShuffleGateway(response: today, knownDay: isRefused ? nil : known),
            cache: cache,
            liveWrites: DailyChallengeLiveWriteClock()
        )

        _ = try await service.loadToday(currentUserID: user)

        #expect(cache.load(ownerUserID: user) == (asksForToday ? today : known))
    }

    @Test func responseIsSavedWhenNoLiveResultLandedWhileItWasInFlight() async throws {
        let endsAt = Date().addingTimeInterval(3_600)
        let cache = LockedSnapshotCache()
        let clock = DailyChallengeLiveWriteClock()
        // A live result from before the request does not make the response stale.
        clock.recordLiveWrite(row(dayID: dayID, endsAt: endsAt), ownerUserID: user, cache: cache)
        let response = row(dayID: dayID, endsAt: endsAt, partnerAnswered: true)
        let service = DailyChallengeService(
            gateway: GatedShuffleGateway(response: response, isOpen: true),
            locale: Locale(identifier: "en_US"),
            cache: cache,
            liveWrites: clock
        )

        _ = try await service.shuffleQuestion(
            currentUserID: user,
            operation: dailyFixedClientOperation()
        )

        #expect(cache.load(ownerUserID: user) == response)
    }

    @Test func responseForANewDayReplacesALiveResultOfTheOldDay() throws {
        let endsAt = Date().addingTimeInterval(3_600)
        let newDayID = dailyFixedUUID("a1a1a1a1-0000-0000-0000-0000000000d2")
        let cache = LockedSnapshotCache()
        let clock = DailyChallengeLiveWriteClock()
        let response = row(dayID: newDayID, endsAt: endsAt.addingTimeInterval(86_400))
        let start = clock.count(ownerUserID: user)
        clock.recordLiveWrite(row(dayID: dayID, endsAt: endsAt), ownerUserID: user, cache: cache)

        let used = clock.saveResponse(response, ownerUserID: user, since: start, cache: cache)

        #expect(used == response)
        #expect(cache.load(ownerUserID: user) == response)
    }

    @Test func responseForAnOlderDayKeepsTheNewerLiveResult() throws {
        let endsAt = Date().addingTimeInterval(3_600)
        let yesterdayID = dailyFixedUUID("a1a1a1a1-0000-0000-0000-0000000000d3")
        let cache = LockedSnapshotCache()
        let clock = DailyChallengeLiveWriteClock()
        let live = row(dayID: dayID, endsAt: endsAt)
        let start = clock.count(ownerUserID: user)
        clock.recordLiveWrite(live, ownerUserID: user, cache: cache)

        let used = clock.saveResponse(
            row(dayID: yesterdayID, endsAt: endsAt.addingTimeInterval(-86_400)),
            ownerUserID: user,
            since: start,
            cache: cache
        )

        #expect(used == live)
        #expect(cache.load(ownerUserID: user) == live)
    }

    @Test func feedReturnsAtOnceWithoutAnActiveCouple() async {
        let transport = DailyPushTransport()
        let feed = DailyChallengeLiveFeed(cache: LockedSnapshotCache())

        await feed.run(
            session: SyncSession(userID: user, activeCoupleID: nil),
            live: liveService(transport)
        )

        #expect(transport.openedPaths.value.isEmpty)
    }

    @Test func aResponseInFlightDuringAPrivacyPurgeIsNotWrittenBack() {
        let cache = LockedSnapshotCache()
        let clock = DailyChallengeLiveWriteClock()
        let response = row(dayID: dayID, endsAt: Date().addingTimeInterval(3_600))
        let start = clock.count(ownerUserID: user)

        // Sign-out or leaving the relationship wipes the cache while a load is out.
        clock.notePurge()
        cache.clearAll()
        let used = clock.saveResponse(response, ownerUserID: user, since: start, cache: cache)

        #expect(used == response)
        #expect(cache.load(ownerUserID: user) == nil)
    }
}
