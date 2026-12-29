#if targetEnvironment(simulator)
import Foundation
import StoreKit
import StoreKitTest
import Testing
@testable import PaeoniaApp

/// A streak payment ends with the streak back or with a notice. In this suite because StoreKit has one
/// store for the whole process.
extension PurchaseWithoutAccountTests {
    private static let redeem = "access:redeem_streak_restore"

    @Test(arguments: UnusedStreakPayment.Reason.allCases.filter { $0.isFinal })
    func aPaymentTheServerNeverUsesIsKeptUntilTheNoticeIsRead(_ reason: UnusedStreakPayment.Reason) async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        shop.server.refuseStreakPayment(reason.rawValue)
        try await shop.buyStreak()
        shop.service.configure(userID: shop.server.account.uuidString)
        #expect(await waitUntil { @MainActor in shop.service.unusedStreakPayments.map(\.reason) == [reason] })

        // The app is closed after the server's no, before the notice is on the screen.
        let reopened = shop.relaunchedService()
        #expect(reopened.unusedStreakPayments.isEmpty)
        reopened.configure(userID: shop.server.account.uuidString)
        defer { reopened.stopTransactionListener() }
        #expect(await waitUntil { @MainActor in reopened.unusedStreakPayments.map(\.reason) == [reason] })
        #expect(await shop.unfinished() == 1)

        let payment = try #require(reopened.unusedStreakPayments.first)
        reopened.closeUnusedStreakPayment(payment)
        #expect(reopened.unusedStreakPayments.isEmpty)
        #expect(await shop.hasFinishedAll())

        // It comes once.
        let next = shop.relaunchedService()
        next.configure(userID: shop.server.account.uuidString)
        defer { next.stopTransactionListener() }
        #expect(await next.recoverPendingStreakRestores() == nil)
        #expect(next.unusedStreakPayments.isEmpty)
    }

    /// A phone whose clock is ahead sells the restore on the free save day. The payment counts when the day is over,
    /// and until then no second one is sold.
    @Test func aPaymentOnTheFreeDayWaits() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        shop.server.refuseStreakPayment("No streak is available to restore")
        try await shop.buyStreak()
        shop.service.configure(userID: shop.server.account.uuidString)
        #expect(await waitUntil { shop.server.asks(Self.redeem) == 1 })
        #expect(await shop.service.recoverPendingStreakRestores() == 0)
        #expect(shop.service.unusedStreakPayments.isEmpty)
        #expect(await shop.unfinished() == 1)

        shop.server.refuseStreakPayment(nil)
        #expect(await shop.service.recoverPendingStreakRestores() == 12)
        #expect(await shop.hasFinishedAll())
    }

    @Test func aPaymentWithoutASubscriptionSaysSoOnceAndCountsWhenThereIsOneAgain() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        shop.server.refuseStreakPayment(
            UnusedStreakPayment.Reason.needsSubscription.rawValue, code: "no_entitled_couple"
        )
        try await shop.buyStreak()
        shop.service.configure(userID: shop.server.account.uuidString)
        #expect(await waitUntil { @MainActor in
            shop.service.unusedStreakPayments.map(\.reason) == [.needsSubscription]
        })
        shop.service.closeUnusedStreakPayment(try #require(shop.service.unusedStreakPayments.first))
        #expect(shop.service.unusedStreakPayments.isEmpty)

        // The next launch asks again and stays quiet. The payment still counts as waiting, so no second one is sold.
        let reopened = shop.relaunchedService()
        reopened.configure(userID: shop.server.account.uuidString)
        defer { reopened.stopTransactionListener() }
        #expect(await reopened.recoverPendingStreakRestores() == 0)
        #expect(reopened.unusedStreakPayments.isEmpty)
        #expect(await shop.unfinished() == 1)

        // The server has just said no, so opening the app again doesn't ask. The subscription's return does.
        shop.server.refuseStreakPayment(nil)
        await reopened.resendWaitingStreakPayment(accessReturned: false)
        #expect(await shop.unfinished() == 1)
        await reopened.resendWaitingStreakPayment(accessReturned: true)
        #expect(await shop.hasFinishedAll())
    }

    /// The app starts without a connection, so the payment never reaches the server. Both the connection and the
    /// subscription are back before the app is closed again.
    @Test func aPaymentThatNeverLeftThePhoneIsSentWhenTheSubscriptionIsBack() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        shop.server.loseNextAccountToken()
        try await shop.buyStreak()
        shop.service.configure(userID: shop.server.account.uuidString)
        #expect(await waitUntil { shop.server.hasLostAccountToken })
        #expect(shop.server.asks(Self.redeem) == 0)

        await shop.service.resendWaitingStreakPayment(accessReturned: true)
        #expect(await shop.hasFinishedAll())
    }

    /// The partner's payment brings the streak back while the buyer still reads that their own waits.
    @Test func aFinalAnswerStaysWhenTheBuyerClosesTheNoticeBeforeIt() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        shop.server.refuseStreakPayment(
            UnusedStreakPayment.Reason.needsSubscription.rawValue, code: "no_entitled_couple"
        )
        try await shop.buyStreak()
        shop.service.configure(userID: shop.server.account.uuidString)
        #expect(await waitUntil { @MainActor in !shop.service.unusedStreakPayments.isEmpty })
        let open = try #require(shop.service.unusedStreakPayments.first)

        shop.server.refuseStreakPayment(UnusedStreakPayment.Reason.alreadyBack.rawValue)
        await shop.service.resendWaitingStreakPayment(accessReturned: true)
        shop.service.closeUnusedStreakPayment(open)
        #expect(shop.service.unusedStreakPayments.map(\.reason) == [.alreadyBack])
        #expect(await shop.unfinished() == 1)
    }

    @Test func theNoticeIsOnlyForTheBuyer() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        shop.server.refuseStreakPayment(UnusedStreakPayment.Reason.tooLate.rawValue)
        try await shop.buyStreak()

        shop.server.hold(Self.redeem)
        shop.service.configure(userID: shop.server.account.uuidString)
        let recovery = Task { await shop.service.recoverPendingStreakRestores() }
        #expect(await waitUntil { shop.server.asks(Self.redeem) > 0 })
        shop.service.configure(userID: UUID().uuidString)
        shop.server.release()
        _ = await recovery.value

        #expect(shop.service.unusedStreakPayments.isEmpty)
    }
}
#endif
