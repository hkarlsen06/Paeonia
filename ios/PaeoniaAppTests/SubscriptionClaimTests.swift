#if targetEnvironment(simulator)
import Foundation
import OSLog
import StoreKit
import StoreKitTest
import Testing
import UIKit
@testable import PaeoniaApp

/// The paywall's own claims (`SubscriptionClaims`).
extension PurchaseWithoutAccountTests {
    private static let access = "access:get_access_snapshot"
    private static let verify = "access:verify_purchase"

    // MARK: What it claims

    @Test func thePaywallClaimsItWithoutAskingForAPassword() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        // Restore asks the App Store who it is, and fails here because of it.
        try await shop.store.setSimulatedError(.generic(.unknown), forAPI: .appStoreSync)
        await #expect(throws: PaeoniaPurchaseError.self) {
            shop.service.configure(userID: shop.server.account.uuidString)
            return try await shop.service.restorePurchases()
        }

        #expect(await shop.claims.claim(for: try shop.claimant()))
        let upload = try #require(shop.server.uploads.first)
        let phone = try #require(AppStore.deviceVerificationID)
        #expect(shop.server.uploads.count == 1)
        #expect(upload["deviceVerificationId"] as? String == phone.uuidString)
        #expect(await shop.unfinished() == 0)
    }

    @Test func onlyARunningSubscriptionWithoutAnAccountIsClaimed() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        let claimant = try shop.claimant()
        #expect(await !shop.claims.claim(for: claimant))

        for token in [shop.server.token, UUID()] {
            _ = try await shop.store.buyProduct(identifier: PurchaseShop.product, options: [.appAccountToken(token)])
            #expect(await !shop.claims.claim(for: claimant))
            shop.store.clearTransactions()
        }

        let refunded = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        try shop.store.refundTransaction(identifier: UInt(refunded.id))
        #expect(await !shop.claims.claim(for: claimant))
        shop.store.clearTransactions()

        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        try shop.store.expireSubscription(productIdentifier: PurchaseShop.product)
        #expect(await !shop.claims.claim(for: claimant))

        // None of them was worth a question to the server either.
        #expect(shop.server.asks(Self.access) == 0)
        #expect(shop.server.uploads.isEmpty)
    }

    @Test func thePurchaseItselfMustQualify() {
        let now = Date.now
        let later = now.addingTimeInterval(60)
        #expect(UnclaimedSubscription(expires: later).isClaimable(now: now))
        #expect(!UnclaimedSubscription(expires: now).isClaimable(now: now))
        #expect(!UnclaimedSubscription(expires: nil).isClaimable(now: now))
        #expect(!UnclaimedSubscription(ownership: .familyShared, expires: later).isClaimable(now: now))
        #expect(!UnclaimedSubscription(namesAccount: true, expires: later).isClaimable(now: now))
        #expect(!UnclaimedSubscription(isRevoked: true, expires: later).isClaimable(now: now))
        #expect(!UnclaimedSubscription(productType: .nonRenewable, expires: later).isClaimable(now: now))
        #expect(!UnclaimedSubscription(productID: "no.paeonia.streak.restore", expires: later).isClaimable(now: now))
    }

    // MARK: Who it claims for

    @Test func theServerMustSayNowThatThisAccountHasNoAccess() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        let claimant = try shop.claimant()

        // The paywall stood on something saved: the account has access, or the server can't be reached.
        shop.server.answerAccess(hasAccess: true)
        #expect(await !shop.claims.claim(for: claimant))
        shop.server.answerAccess(isDown: true)
        #expect(await !shop.claims.claim(for: claimant))
        // The sign-in belongs to someone else than the paywall.
        shop.server.answerAccess(for: UUID())
        #expect(await !shop.claims.claim(for: claimant))
        #expect(shop.server.asks(Self.access) == 3)
        #expect(shop.server.uploads.isEmpty)

        shop.server.answerAccess()
        #expect(await shop.claims.claim(for: claimant))
    }

    @Test func anotherAccountOnThePhoneGetsNothing() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        let claimant = try shop.claimant()
        // The account changed before the claim, while it asked the server, and right before it was sent.
        shop.signIn(UUID())
        #expect(await !shop.claims.claim(for: claimant))
        #expect(shop.server.asks(Self.access) == 0)

        shop.signIn(shop.server.account)
        shop.server.hold(Self.access)
        let claim = Task { await shop.claims.claim(for: claimant) }
        #expect(await waitUntil { @MainActor in shop.server.asks(Self.access) == 1 })
        shop.signIn(UUID())
        shop.server.release()
        #expect(await !claim.value)

        shop.signIn(shop.server.account)
        shop.beforeSending { shop.signIn(UUID()) }
        #expect(await !shop.claims.claim(for: claimant))
        #expect(shop.server.asks(Self.access) == 2)
        #expect(shop.server.uploads.isEmpty)
    }

    @Test func aClaimThatLandsAfterAnAccountChangeLetsNobodyElseIn() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        let claim = try await shop.claimOnItsWay()
        shop.signIn(UUID())
        // The new account taps Subscribe, which waits and then buys.
        let purchase = Task { await shop.claims.settle() }
        shop.server.release()
        #expect(await !claim.value)
        #expect(await !purchase.value)
    }

    @Test func aClaimLetsInOnlyTheAccountItWasFor() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        // Two wait for the same claim, and the account changes as soon as one of them hears of it.
        let claim = try await shop.claimOnItsWay { shop.signIn(UUID()) }
        let purchase = Task {
            defer { shop.signIn(UUID()) }
            return await shop.claims.settle()
        }
        try await Task.sleep(for: .milliseconds(100))
        shop.server.release()
        #expect(await [claim.value, purchase.value].count { $0 } == 1)
    }

    @Test func onlyASettledPaywallNamesAClaimant() throws {
        let account = UUID()
        func claimant(
            _ route: AccessRoute = .limitedAuthenticated, invites: Bool = false, joins: Bool = false,
            restoreRequest: RemoteRestoreRequest? = nil, settled: Bool = true
        ) -> SubscriptionClaimant? {
            let session = PurchaseShop.session(account)
            let resolution = AccessRouteResolution(route: route, snapshot: AccessRouteSnapshot(
                userEntitlement: nil, coupleEntitlement: nil, relationshipState: nil,
                restoreRequest: restoreRequest, hasPendingInvite: invites
            ))
            return SubscriptionClaimant(
                route: settled ? .access(session, resolution)
                    : .resolvingAccess(session, previous: resolution, holding: .limitedAuthenticated),
                isJoiningPartner: joins
            )
        }

        #expect(claimant()?.account == account)
        #expect(claimant(.pairedPaywalled)?.account == account)
        for route in [AccessRoute.unpaired, .invitePending, .paired, .relationshipEndedNotice, .accountClosed] {
            #expect(claimant(route) == nil)
        }
        #expect(claimant(settled: false) == nil)
        #expect(claimant(joins: true) == nil)
        #expect(claimant(invites: true) == nil)
        let request = RemoteRestoreRequest(
            inviteID: UUID(), partnerUserID: UUID(), partnerName: nil, partnerProfilePhotoAssetID: nil,
            requestedAt: .now
        )
        #expect(claimant(restoreRequest: request) == nil)
        #expect(SubscriptionClaimant(route: .signedOut, isJoiningPartner: false) == nil)
    }

    @Test func aServerThatDoesNotAnswerIsAskedAtTheNextLook() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        shop.server.answerAccess(isDown: true)
        shop.server.hold(Self.access)
        let claimant = try shop.claimant()
        let claim = Task { await shop.relaunchedClaims(looks: [.zero, .zero]).claim(for: claimant) }
        #expect(await waitUntil { @MainActor in shop.server.asks(Self.access) == 1 })
        shop.server.release()
        shop.server.answerAccess()
        #expect(await claim.value)
        #expect(shop.server.asks(Self.access) == 2)
        #expect(shop.server.uploads.count == 1)
    }

    // MARK: How often

    @Test func aPurchaseThatOpensNothingLetsNobodyIn() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        shop.server.openNothing()
        #expect(await !shop.claims.claim(for: try shop.claimant()))
        #expect(shop.server.uploads.count == 1)
    }

    @Test(arguments: ["53300", "purchase_linked_to_another_account"])
    func aServerThatSaysNoIsTriedTwiceAnHour(code: String) async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        shop.server.refuse(code: code)
        for _ in 0..<3 {
            #expect(await !shop.claims.claim(for: try shop.claimant()))
            #expect(await !shop.relaunchedClaims().claim(for: try shop.claimant()))
        }
        #expect(shop.server.uploads.count == 2)

        // Restore has its own say, whatever the paywall tried.
        shop.server.refuse(code: nil)
        shop.service.configure(userID: shop.server.account.uuidString)
        #expect(try await shop.service.restorePurchases())
    }

    @Test func theHourEnds() throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let notes = SubscriptionClaimNotes(defaults: defaults)
        let (account, start) = (UUID(), Date(timeIntervalSince1970: 1_800_000_000))
        func allows(after minutes: Double, _ user: UUID? = nil) -> Bool {
            notes.allowClaim(by: user ?? account, now: start.addingTimeInterval(minutes * 60))
        }
        notes.noteClaim(by: account, now: start)
        #expect(allows(after: 0))
        notes.noteClaim(by: account, now: start.addingTimeInterval(20 * 60))
        #expect(!allows(after: 20))
        #expect(!allows(after: 59))
        #expect(allows(after: 60))
        #expect(allows(after: 20, UUID()))
        // Setting the clock back gives nothing extra.
        #expect(!allows(after: -30))
    }

    // MARK: Meeting what the person does

    @Test func nothingIsSentWhileSomethingIsOpenOverThePaywall() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        let app = try #require(PaeoniaAppWindow.rootViewController)
        app.present(UIAlertController(title: "Delete account?", message: nil, preferredStyle: .alert), animated: false)
        defer { app.dismiss(animated: false) }
        #expect(PaeoniaAppWindow.isCovered)
        shop.server.hold(Self.access)
        let claimant = try shop.claimant()
        let claim = Task { await shop.relaunchedClaims(looks: [.zero, .zero]).claim(for: claimant) }
        #expect(await waitUntil { @MainActor in shop.server.asks(Self.access) == 1 })
        shop.server.release()
        shop.server.hold(Self.access)

        // The first look found it and left it alone. The next one comes after the person closed it.
        #expect(await waitUntil { @MainActor in shop.server.asks(Self.access) == 2 })
        #expect(shop.server.uploads.isEmpty)
        app.dismiss(animated: false)
        #expect(await waitUntil { @MainActor in !PaeoniaAppWindow.isCovered })
        shop.server.release()
        #expect(await claim.value)
        #expect(shop.server.uploads.count == 1)
    }

    @Test func leavingBeforeItIsSentCallsItOff() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        shop.server.hold(Self.access)
        let model = shop.paywall()
        let claim = Task { await model.claimSubscription(for: try shop.claimant()) }
        #expect(await waitUntil { @MainActor in shop.server.asks(Self.access) == 1 })
        claim.cancel()
        shop.server.release()
        #expect(try await !claim.value)
        #expect(shop.server.uploads.isEmpty)
    }

    @Test func comingBackWaitsForTheOneOnItsWay() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        shop.server.hold(Self.verify)
        let model = shop.paywall()
        let left = Task { await model.claimSubscription(for: try shop.claimant()) }
        #expect(await waitUntil { @MainActor in !shop.server.uploads.isEmpty })
        left.cancel()
        let back = Task { await model.claimSubscription(for: try shop.claimant()) }
        try await Task.sleep(for: .milliseconds(100))
        shop.server.release()
        #expect(try await !left.value)
        #expect(try await back.value)
        #expect(shop.server.uploads.count == 1)
        #expect(await shop.unfinished() == 0)
    }

    @Test(arguments: [true, false])
    func subscribeAndRestoreCallOffAClaimThatIsNotSent(restores: Bool) async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        shop.service.configure(userID: shop.server.account.uuidString)
        shop.server.hold(Self.access)
        let model = shop.paywall()
        let claim = Task { await model.claimSubscription(for: try shop.claimant()) }
        #expect(await waitUntil { @MainActor in shop.server.asks(Self.access) == 1 })

        var bought = 0
        if restores {
            #expect(await model.restorePurchases())
        } else {
            #expect(await model.runPurchase { bought += 1; return true })
        }
        shop.server.release()
        #expect(try await !claim.value)
        #expect(bought == (restores ? 0 : 1))
        #expect(shop.server.uploads.count == (restores ? 1 : 0))
        #expect(!model.claimLetPersonIn)
    }

    @Test(arguments: [true, false])
    func subscribeAndRestoreWaitForAClaimOnItsWay(restores: Bool) async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        shop.server.hold(Self.verify)
        let model = shop.paywall()
        let claim = Task { await model.claimSubscription(for: try shop.claimant()) }
        #expect(await waitUntil { @MainActor in !shop.server.uploads.isEmpty })

        var bought = 0
        let tap = Task {
            guard !restores else { return await model.restorePurchases() }
            return await model.runPurchase { bought += 1; return true }
        }
        #expect(await waitUntil { @MainActor in model.isBusyWithStore })
        shop.server.release()
        // The tap lets the person in, and only the tap, so they get in once.
        #expect(await tap.value)
        #expect(try await !claim.value)
        #expect(model.claimLetPersonIn)
        #expect(bought == 0)
        #expect(shop.server.uploads.count == 1)
    }

    /// The one test that takes the real five seconds, twice.
    @Test(arguments: [true, false])
    func aClaimWithoutAnAnswerHoldsNobodyUp(isTapped: Bool) async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        let claim = try await shop.claimOnItsWay()
        let start = ContinuousClock.now
        if isTapped {
            var bought = 0
            #expect(await shop.paywall().runPurchase { bought += 1; return true })
            #expect(bought == 1)
        } else {
            // Someone else signs in, and their paywall looks for itself.
            let other = UUID()
            shop.signIn(other)
            #expect(await !shop.claims.claim(for: try shop.claimant(other)))
        }
        #expect(start.duration(to: .now) < .seconds(8))
        #expect(await !claim.value)
    }

    @Test func subscribeGoesOnAfterAClaimThatFailed() async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        shop.server.refuse(code: "purchase_linked_to_another_account")
        let claim = try await shop.claimOnItsWay()
        let model = shop.paywall()
        var bought = 0
        let tap = Task { await model.runPurchase { bought += 1; return true } }
        #expect(await waitUntil { @MainActor in model.isPurchasing })
        #expect(bought == 0)
        shop.server.release()
        #expect(await tap.value)
        #expect(await !claim.value)
        #expect(bought == 1)
    }

    @Test(arguments: ["purchase_linked_to_another_account", "53300"])
    func aFailedClaimLeavesThePaywallAsItWas(code: String) async throws {
        let shop = try PurchaseShop()
        defer { shop.close() }
        _ = try await shop.store.buyProduct(identifier: PurchaseShop.product)
        shop.server.refuse(code: code)
        let model = shop.paywall()
        let start = Date.now
        #expect(await !model.claimSubscription(for: try shop.claimant()))
        #expect(shop.server.uploads.count == 1)
        #expect(model.error == nil)
        #expect(model.runningAction == nil)
        #expect(await shop.unfinished() == 1)

        // Nothing this app logged meanwhile names the phone.
        let phone = try #require(AppStore.deviceVerificationID).uuidString
        let logs = try OSLogStore(scope: .currentProcessIdentifier)
        #expect(try !logs.getEntries(at: logs.position(date: start)).contains {
            $0.date >= start && $0.composedMessage.localizedCaseInsensitiveContains(phone)
        })
    }
}

private extension PurchaseShop {
    static func session(_ account: UUID) -> AuthSession {
        AuthSession(
            id: account.uuidString, provider: .apple, displayName: "Mina", timeZoneID: "Europe/Oslo",
            profileStatus: .complete
        )
    }

    func claimant(_ account: UUID? = nil) throws -> SubscriptionClaimant {
        let resolution = AccessRouteResolution(route: .limitedAuthenticated, snapshot: AccessRouteSnapshot(
            userEntitlement: nil, coupleEntitlement: nil, relationshipState: nil, hasPendingInvite: false
        ))
        return try #require(SubscriptionClaimant(
            route: .access(Self.session(account ?? server.account), resolution), isJoiningPartner: false
        ))
    }

    func paywall() -> PaywallViewModel {
        PaywallViewModel(userID: nil, storeKitService: service, claims: claims, pairingService: nil)
    }

    /// A claim the server has and has not answered.
    func claimOnItsWay(whenItEnds change: @escaping () -> Void = {}) async throws -> Task<Bool, Never> {
        server.hold("access:verify_purchase")
        let claimant = try claimant()
        let claim = Task {
            defer { change() }
            return await claims.claim(for: claimant)
        }
        #expect(await waitUntil { @MainActor in !self.server.uploads.isEmpty })
        return claim
    }
}
#endif
