import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
extension StreakRestoreViewModelTests {
    // MARK: - Stale sheet

    @Test func partnerRestoringFirstStopsThePurchase() async {
        let service = FakeStreakRestoreStoreKit(result: .success(30))
        let viewModel = StreakRestoreViewModel(
            streak: .restorable(count: 30),
            userID: "user",
            storeKitService: service,
            latestStreak: { .restoredByPartner(count: 31) }
        )

        let didPurchase = await viewModel.purchase()
        let secondAttempt = await viewModel.purchase()

        #expect(!didPurchase)
        #expect(!secondAttempt)
        #expect(viewModel.error == .streakAlreadyBack)
        #expect(service.redeemCallCount == 0)
    }

    @Test func offerThatClosedSinceOpeningStopsThePurchase() async {
        let service = FakeStreakRestoreStoreKit(result: .success(30))
        let viewModel = StreakRestoreViewModel(
            streak: .restorable(count: 30),
            userID: "user",
            storeKitService: service,
            latestStreak: { .closedOffer() }
        )

        let didPurchase = await viewModel.purchase()

        #expect(!didPurchase)
        #expect(viewModel.error == .streakExpired)
        #expect(service.redeemCallCount == 0)
    }

    @Test func unreadableLatestStreakDoesNotStopThePurchase() async {
        let service = FakeStreakRestoreStoreKit(result: .success(30))
        let viewModel = StreakRestoreViewModel(
            streak: .restorable(count: 30),
            userID: "user",
            storeKitService: service,
            latestStreak: { nil }
        )

        let didPurchase = await viewModel.purchase()

        #expect(didPurchase)
        #expect(service.redeemCallCount == 1)
    }

    // MARK: - Deadline

    @Test func offerWithoutDeadlineHasEnded() {
        #expect(StreakRestoreView.hasEnded(deadline: nil, now: Date(timeIntervalSince1970: 1_000)))
    }

    @Test func offerIsOpenBeforeItsDeadline() {
        let now = Date(timeIntervalSince1970: 1_000)

        #expect(!StreakRestoreView.hasEnded(deadline: now.addingTimeInterval(60), now: now))
    }

    @Test func offerEndsAtItsDeadline() {
        let now = Date(timeIntervalSince1970: 1_000)

        #expect(StreakRestoreView.hasEnded(deadline: now, now: now))
        #expect(StreakRestoreView.hasEnded(deadline: now.addingTimeInterval(-1), now: now))
    }

    /// The deadline is 27 December 00:00 in Oslo, which is 08:00 in Tokyo.
    @Test func midnightDeadlineIsWrittenAsTheDayBefore() throws {
        let deadline = try Date("2026-12-26T23:00:00Z", strategy: .iso8601)
        var oslo = Calendar(identifier: .gregorian)
        oslo.timeZone = try #require(TimeZone(identifier: "Europe/Oslo"))
        var tokyo = oslo
        tokyo.timeZone = try #require(TimeZone(identifier: "Asia/Tokyo"))

        let inOslo = StreakRestoreView.lastMoment(before: deadline, calendar: oslo)
        let written = oslo.dateComponents([.day, .hour, .minute], from: inOslo)
        #expect(written == DateComponents(day: 26, hour: 23, minute: 59))
        #expect(StreakRestoreView.lastMoment(before: deadline, calendar: tokyo) == deadline)
    }
}
