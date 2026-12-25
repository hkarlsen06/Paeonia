import Foundation
import StoreKit
import Synchronization

/// The account whose paywall is on screen, and which of the two paywalls it is.
nonisolated struct SubscriptionClaimant: Equatable, Sendable {
    let account: UUID
    private let paywall: AccessRoute

    /// Nil unless the paywall has settled for a signed-in account that nobody is about to cover: they
    /// are not joining a partner, no invitation of theirs is out, and no former partner asks to come back.
    @MainActor
    init?(route: RootRoute, isJoiningPartner: Bool) {
        guard !isJoiningPartner, case let .access(session, resolution) = route,
              resolution.route == .limitedAuthenticated || resolution.route == .pairedPaywalled,
              !resolution.snapshot.hasPendingInvite, resolution.snapshot.restoreRequest == nil,
              let account = UUID(uuidString: session.id)
        else { return nil }
        self.account = account
        paywall = resolution.route
    }

    /// Whether the server says, about this account, what the paywall on screen says.
    func hasNoAccess(in answer: RemoteAccessSnapshot) -> Bool {
        answer.userEntitlement?.userID == account && answer.restoreRequest == nil
            && AccessRouteResolver().resolution(for: answer, hasPendingInvite: false).route == paywall
    }
}

/// Lets someone in by itself who subscribed outside the app, such as with an offer code redeemed in
/// the App Store, so they need not find Restore Purchases. It is silent, because the paywall was right
/// until it works.
protocol SubscriptionClaiming: AnyObject {
    /// `true` once the server gave `claimant` a subscription that names no account. Cancelling calls it
    /// off until it is on its way to the server. From there only `settle()` ends it early, and a second
    /// call waits for that one instead of sending another.
    func claim(for claimant: SubscriptionClaimant) async -> Bool
    /// Goes before a purchase or a restore, so neither overlaps a claim. Calls off one that is not on
    /// its way yet and waits a few seconds for one that is. `true` when it let the signed-in account in.
    func settle() async -> Bool
}

/// Claims only what StoreKit already has. It never calls `AppStore.sync()`, which asks for a password.
final class SubscriptionClaims: SubscriptionClaiming {
    static let shared = SubscriptionClaims()

    private let service: PaeoniaStoreKitService
    private let clientProvider: PaeoniaConvexClientProvider
    private let notes: SubscriptionClaimNotes
    /// The waits before each look at StoreKit, which can hear of a redeemed code a moment after the
    /// person comes back from the App Store. Only a look that finds one asks the server anything.
    private let looks: [Duration]
    /// How long a tap, or the next account, waits for a claim on its way. On a dead connection it would
    /// be a minute.
    private static let longestWait = Duration.seconds(5)
    private var running: Running?

    init(
        service: PaeoniaStoreKitService = .shared,
        clientProvider: PaeoniaConvexClientProvider = .shared,
        notes: SubscriptionClaimNotes = SubscriptionClaimNotes(),
        looks: [Duration] = [.zero, .seconds(3), .seconds(7)]
    ) {
        self.service = service
        self.clientProvider = clientProvider
        self.notes = notes
        self.looks = looks
    }

    func claim(for claimant: SubscriptionClaimant) async -> Bool {
        while let earlier = running {
            let isMine = earlier.account == claimant.account
            let letIn = await result(of: earlier, atMost: isMine ? nil : Self.longestWait)
            if isMine, earlier.stage.isSent { return letIn }
        }
        guard !Task.isCancelled else { return false }

        let stage = Stage()
        let claim = Running(account: claimant.account, stage: stage, task: Task {
            for wait in looks {
                guard (try? await Task.sleep(for: wait)) != nil else { return false }
                guard notes.allowClaim(by: claimant.account, now: .now),
                      let (transaction, jws) = await unclaimedSubscription() else { continue }
                let letIn = await send(transaction, jws: jws, for: claimant, stage: stage)
                // One that did not go out gets the next look, such as when something was open over the paywall.
                if stage.isSent { return letIn }
            }
            return false
        })
        running = claim
        return await withTaskCancellationHandler {
            await result(of: claim)
        } onCancel: {
            if stage.callOff() { claim.task.cancel() }
        }
    }

    func settle() async -> Bool {
        guard let claim = running else { return false }
        guard !claim.stage.callOff() else {
            claim.task.cancel()
            return false
        }
        return await result(of: claim, atMost: Self.longestWait)
    }

    /// Ends a claim that takes longer than `longest`, which then counts as one that failed.
    private func result(of claim: Running, atMost longest: Duration? = nil) async -> Bool {
        let limit = longest.map { longest in
            Task {
                try await Task.sleep(for: longest)
                claim.task.cancel()
            }
        }
        defer { limit?.cancel() }
        let letIn = await claim.task.value
        if running?.stage === claim.stage { running = nil }
        // Someone else can have signed in while it was on its way.
        let signedIn = try? clientProvider.client().encryption.requireOnlineIdentity().userID
        return letIn && (signedIn == nil || signedIn == claim.account)
    }

    private func unclaimedSubscription() async -> (Transaction, jws: String)? {
        for await result in Transaction.currentEntitlements {
            guard case let .verified(transaction) = result,
                  UnclaimedSubscription.matches(transaction, now: .now)
            else { continue }
            return (transaction, result.jwsRepresentation)
        }
        return nil
    }

    /// `false` when it did not go out either, which `stage` tells apart.
    private func send(
        _ transaction: Transaction, jws: String, for claimant: SubscriptionClaimant, stage: Stage
    ) async -> Bool {
        guard let deviceVerificationID = PaeoniaStoreKitService.deviceVerificationID(toClaim: transaction),
              let client = try? clientProvider.client(),
              let identity = try? client.encryption.requireOnlineIdentity(), identity.userID == claimant.account
        else { return false }

        // The client drops a request once this phone belongs to another account or couple, up to the
        // moment it goes out. The server takes the account from the sign-in, so nothing else can bind it.
        return await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            // The paywall can stand on something saved, so ask again now.
            guard let access = try? await LiveAccessGateway(client: client).loadAccessSnapshot(),
                  claimant.hasNoAccess(in: access),
                  // Letting the person in would close what they have open, such as a report they are writing.
                  !PaeoniaAppWindow.isCovered, stage.send()
            else { return false }
            // Before it goes out, so a claim that is cut off counts too.
            notes.noteClaim(by: claimant.account, now: .now)
            do {
                let response = try await service.upload(
                    transaction: transaction, jwsRepresentation: jws,
                    priceDisplay: service.productDisplayPrice(for: transaction.productID),
                    deviceVerificationID: deviceVerificationID
                )
                await transaction.finish()
                return response.entitled
            } catch {
                return false
            }
        }
    }
}

private struct Running {
    let account: UUID
    let stage: Stage
    let task: Task<Bool, Never>
}

/// Calling a claim off and sending it can never both win.
private nonisolated final class Stage: Sendable {
    private enum Value { case looking, calledOff, sent }
    private let value = Mutex(Value.looking)

    var isSent: Bool { value.withLock { $0 == .sent } }

    /// `false` when it is on its way already.
    func callOff() -> Bool {
        value.withLock {
            if $0 == .looking { $0 = .calledOff }
            return $0 == .calledOff
        }
    }

    /// `false` when it was called off.
    func send() -> Bool {
        value.withLock {
            if $0 == .looking { $0 = .sent }
            return $0 == .sent
        }
    }
}

/// Which subscriptions Paeonia may claim by itself: a running one that this Apple Account bought and
/// that names no Paeonia account. One with an account goes the way every purchase in the app goes.
nonisolated struct UnclaimedSubscription {
    var productID = PaeoniaSubscriptionProductID.coupleMonthly.rawValue
    var productType = Product.ProductType.autoRenewable
    var ownership = Transaction.OwnershipType.purchased
    var namesAccount = false
    var isRevoked = false
    var expires: Date?

    static func matches(_ transaction: Transaction, now: Date) -> Bool {
        UnclaimedSubscription(
            productID: transaction.productID, productType: transaction.productType,
            ownership: transaction.ownershipType, namesAccount: transaction.appAccountToken != nil,
            isRevoked: transaction.revocationDate != nil, expires: transaction.expirationDate
        ).isClaimable(now: now)
    }

    func isClaimable(now: Date) -> Bool {
        guard let expires, expires > now, !isRevoked, !namesAccount else { return false }
        return ownership == .purchased && productType == .autoRenewable
            && PaeoniaSubscriptionProductID(rawValue: productID) != nil
    }
}
