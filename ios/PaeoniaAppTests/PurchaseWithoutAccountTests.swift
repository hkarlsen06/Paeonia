#if targetEnvironment(simulator)
import Foundation
import StoreKit
import Testing
@testable import PaeoniaApp

/// An offer code redeemed in the App Store is a subscription that names no Paeonia account. StoreKit's
/// local test store makes the purchases, and only Paeonia's server is the test's.
@MainActor
@Suite(.serialized)
struct PurchaseWithoutAccountTests {
    @Test func restoreClaimsItAndItsArrivalDoesNot() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        let bought = try await shop.buy()
        #expect(bought.appAccountToken == nil)

        // The app hears of it by itself, and must not give it to whoever is signed in.
        shop.service.configure(userID: shop.server.account.uuidString)
        #expect(await waitUntil { @MainActor in shop.server.asks("access:get_or_create_app_account_token") > 0 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(shop.server.uploads.isEmpty)

        #expect(try await shop.service.restorePurchases())
        let upload = try #require(shop.server.uploads.last)
        let phone = try #require(AppStore.deviceVerificationID)
        #expect(upload["deviceVerificationId"] as? String == phone.uuidString)
        #expect(await shop.unfinished() == 0)
    }

    @Test func restoreFinishesAnExpiredPurchaseWithoutReportingAccess() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        try await shop.buy()
        shop.server.openNothing()
        shop.service.configure(userID: shop.server.account.uuidString)

        #expect(try await !shop.service.restorePurchases())
        #expect(await shop.unfinished() == 0)
    }

    @Test func restoreDoesNotClaimAPurchaseForTheNextPerson() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        try await shop.buy()
        shop.service.configure(userID: shop.server.account.uuidString)
        shop.signIn(UUID())

        await #expect(throws: PaeoniaPurchaseError.userNotConfigured) {
            try await shop.service.restorePurchases()
        }
        #expect(shop.server.uploads.isEmpty)
        #expect(await shop.unfinished() == 1)
    }

    @Test func anotherAccountHavingItIsSaid() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        try await shop.buy()
        shop.server.refuse(code: "purchase_linked_to_another_account")
        shop.service.configure(userID: shop.server.account.uuidString)
        await #expect(throws: PaeoniaPurchaseError.purchaseLinkedToAnotherAccount) {
            try await shop.service.restorePurchases()
        }
        #expect(await shop.unfinished() == 1)
    }

    /// A server from before `deviceVerificationId` refuses a call that has it, so nothing else sends it.
    @Test func aPurchaseInTheAppIsSentAsBefore() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        try await shop.buy(for: shop.server.token)
        shop.service.configure(userID: shop.server.account.uuidString)
        // StoreKit can hand over the same purchase twice, so there may be more than one.
        #expect(await waitUntil { @MainActor in !shop.server.uploads.isEmpty })
        #expect(try await shop.service.restorePurchases())
        #expect(shop.server.uploads.allSatisfy { $0["deviceVerificationId"] == nil })
    }
}
#endif
