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

    @Test func countdownShowsDaysFromADayUp() {
        let now = Date(timeIntervalSince1970: 1_000)
        let left = { (seconds: TimeInterval, locale: String) in
            StreakRestoreCountdownText.format(
                deadline: now.addingTimeInterval(seconds),
                now: now,
                locale: Locale(identifier: locale)
            )
        }

        #expect(left(86_399, "en") == "23:59:59")
        #expect(left(86_400, "en") == "1 day, 00:00:00")
        #expect(left(29 * 86_400 + 17 * 3_600 + 28 * 60 + 41, "en") == "29 days, 17:28:41")
        #expect(left(2 * 86_400 + 3, "nb") == "2 dager, 00:00:03")
    }
}
