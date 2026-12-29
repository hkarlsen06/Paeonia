import Foundation
import Observation
import StoreKit

extension Notification.Name {
    nonisolated static let paeoniaSubscriptionDidUpdate = Notification.Name(
        "paeonia.subscription.didUpdate"
    )
}

@Observable
final class PaeoniaStoreKitService: PaeoniaStoreKitServicing {
    static let shared = PaeoniaStoreKitService()

    private(set) var products: [Product] = []
    private(set) var unusedStreakPayments: [UnusedStreakPayment] = []
    /// When a streak payment that can still count was last tried. Nil when none waits.
    @ObservationIgnored private var streakPaymentWaitedAt: Date?

    private let clientProvider: PaeoniaConvexClientProvider
    private let defaults: UserDefaults
    private var userID: String?
    private var appAccountToken: UUID?
    @ObservationIgnored private var transactionUpdatesTask: Task<Void, Never>?
    /// Works through transactions left unfinished since the last launch, such as
    /// sandbox renewals that arrived while the app was closed. StoreKit shows no
    /// payment sheet while any are left, so purchases wait for this first.
    @ObservationIgnored private var unfinishedTransactionsTask: Task<Void, Never>?

    init(clientProvider: PaeoniaConvexClientProvider = .shared, defaults: UserDefaults = .standard) {
        self.clientProvider = clientProvider
        self.defaults = defaults
    }

    func configure(userID: String) {
        guard self.userID != userID else {
            return
        }

        self.userID = userID
        appAccountToken = nil
        unusedStreakPayments = []
        streakPaymentWaitedAt = nil
        startTransactionListener()
    }

    func stopTransactionListener() {
        unfinishedTransactionsTask?.cancel()
        unfinishedTransactionsTask = nil
        transactionUpdatesTask?.cancel()
        transactionUpdatesTask = nil
        userID = nil
        appAccountToken = nil
        unusedStreakPayments = []
        streakPaymentWaitedAt = nil
    }

    func loadProducts() async throws {
        let productIDs = PaeoniaSubscriptionProductID.allCases.map(\.rawValue)
            + PaeoniaConsumableProductID.allCases.map(\.rawValue)
        products = try await Product.products(for: productIDs)
    }

    func product(for productID: PaeoniaSubscriptionProductID) -> Product? {
        products.first { $0.id == productID.rawValue }
    }

    func product(for productID: PaeoniaConsumableProductID) -> Product? {
        products.first { $0.id == productID.rawValue }
    }

    /// Returns `true` once the server has confirmed the purchase and `false` when
    /// the user closed the App Store sheet. Throws `.pendingApproval` when the
    /// purchase waits for approval (Ask to Buy); the transaction listener confirms
    /// it later. A purchase that went through but could not be confirmed stays
    /// unfinished and throws `.serverConfirmationFailed`, so Restore can retry it.
    func purchase(_ product: Product) async throws -> Bool {
        let token = try await configuredAppAccountToken()
        let purchaseResult: Product.PurchaseResult

        do {
            purchaseResult = try await purchaseAfterUnfinishedTransactions(product, token: token)
        } catch StoreKitError.userCancelled {
            return false
        } catch {
            throw PaeoniaPurchaseError.purchaseFailed
        }

        switch purchaseResult {
        case let .success(verification):
            guard case let .verified(transaction) = verification else {
                throw PaeoniaPurchaseError.verificationFailed
            }

            try await confirmPaidPurchase(
                transaction: transaction,
                jwsRepresentation: verification.jwsRepresentation,
                priceDisplay: product.displayPrice
            )

            await transaction.finish()

            return true
        case .pending:
            throw PaeoniaPurchaseError.pendingApproval
        case .userCancelled:
            return false
        @unknown default:
            return false
        }
    }

    func hasActiveFreeTrial() async -> Bool {
        for await result in Transaction.currentEntitlements {
            guard case let .verified(transaction) = result,
                  PaeoniaSubscriptionProductID(rawValue: transaction.productID) != nil
            else {
                continue
            }
            if transaction.offer?.paymentMode == .freeTrial {
                return true
            }
        }
        return false
    }

    /// Asks the App Store for this Apple ID's subscriptions and sends each one to
    /// the server. A subscription bought with another Paeonia account is sent too,
    /// because the server moves it here when that account was deleted. One bought
    /// outside the app, such as an offer code redeemed in the App Store, names no
    /// Paeonia account, and the first account that sends it keeps it. Returns
    /// `false` when there is nothing to restore. Throws
    /// `.purchaseLinkedToAnotherAccount` when the only subscription belongs to a
    /// different Paeonia account, and `.cancelled` when the user closes the App
    /// Store sign-in sheet.
    func restorePurchases() async throws -> Bool {
        // The first account to send a redeemed code keeps it. The App Store can keep us
        // waiting past a sign-out, so bind every request to the person who tapped Restore.
        let identity = try clientProvider.client().encryption.requireIdentity()
        guard let userID, UUID(uuidString: userID) == identity.userID else {
            throw PaeoniaPurchaseError.userNotConfigured
        }
        return try await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
            try await restoreForCurrentAccount()
        }
    }

    private func restoreForCurrentAccount() async throws -> Bool {
        let token = try await configuredAppAccountToken()

        do {
            try await AppStore.sync()
        } catch StoreKitError.userCancelled {
            throw PaeoniaPurchaseError.cancelled
        } catch {
            throw PaeoniaPurchaseError.restoreFailed
        }

        var restoredAccess = false
        var foundAnotherAccountsPurchase = false

        for await result in Transaction.currentEntitlements {
            guard case let .verified(transaction) = result,
                  PaeoniaSubscriptionProductID(rawValue: transaction.productID) != nil
            else {
                continue
            }

            let deviceVerificationID = Self.deviceVerificationID(toClaim: transaction)
            guard transaction.appAccountToken != nil || deviceVerificationID != nil else {
                continue
            }

            let displayPrice = productDisplayPrice(for: transaction.productID)
            do {
                let response = try await confirm(
                    transaction: transaction,
                    jwsRepresentation: result.jwsRepresentation,
                    priceDisplay: displayPrice,
                    deviceVerificationID: deviceVerificationID
                )
                restoredAccess = restoredAccess || response.entitled
            } catch PaeoniaPurchaseError.purchaseLinkedToAnotherAccount where transaction.appAccountToken != token {
                foundAnotherAccountsPurchase = true
                continue
            }
            // A purchase that was paid for but never confirmed is still
            // unfinished. Now that the server has it, finish it.
            await transaction.finish()
        }

        if !restoredAccess && foundAnotherAccountsPurchase {
            throw PaeoniaPurchaseError.purchaseLinkedToAnotherAccount
        }

        return restoredAccess
    }

    func redeemStreakRestore() async throws -> Int? {
        guard let product = product(for: .streakRestore) else {
            throw PaeoniaPurchaseError.productUnavailable
        }

        let token = try await configuredAppAccountToken()
        let purchaseResult: Product.PurchaseResult

        do {
            purchaseResult = try await purchaseAfterUnfinishedTransactions(product, token: token)
        } catch StoreKitError.userCancelled {
            return nil
        } catch {
            throw PaeoniaPurchaseError.purchaseFailed
        }

        switch purchaseResult {
        case let .success(verification):
            guard case let .verified(transaction) = verification else {
                throw PaeoniaPurchaseError.verificationFailed
            }

            let restoredCount = try await confirmStreakRestore(
                transaction: transaction,
                jwsRepresentation: verification.jwsRepresentation
            )

            // Only consume the purchase once the server has applied it.
            await transaction.finish()

            return restoredCount
        case .pending:
            // Ask to Buy: the restore lands later through the transaction listener
            // if it is approved. Callers show that it is waiting, not a cancel.
            throw PaeoniaPurchaseError.pendingApproval
        case .userCancelled:
            return nil
        @unknown default:
            return nil
        }
    }

    @discardableResult
    func recoverPendingStreakRestores() async -> Int? {
        let token = try? await configuredAppAccountToken()
        var recoveredCount: Int?

        for await result in Transaction.unfinished {
            guard case let .verified(transaction) = result else {
                continue
            }

            guard PaeoniaConsumableProductID(rawValue: transaction.productID) != nil else {
                continue
            }

            if let token, let transactionToken = transaction.appAccountToken, transactionToken != token {
                continue
            }

            do {
                recoveredCount = try await confirmStreakRestore(
                    transaction: transaction,
                    jwsRepresentation: result.jwsRepresentation
                )
                await transaction.finish()
            } catch {
                // Leave it unfinished so the next attempt can retry; the server
                // restore is idempotent, so a replay never restores twice.
                recoveredCount = Self.pendingRestoreCount(recoveredCount, afterFailure: error)
            }
        }

        return recoveredCount
    }

    /// A paid restore that the server has not confirmed yet still counts as
    /// pending (0), so the sheet waits for it instead of selling a second one.
    /// A restore the server refused for good, or one that belongs to another
    /// account, does not hold up this person's purchase.
    static func pendingRestoreCount(_ count: Int?, afterFailure error: any Error) -> Int? {
        switch error as? PaeoniaPurchaseError {
        case .streakPaymentUnused, .purchaseLinkedToAnotherAccount: count
        default: count ?? 0
        }
    }

    func closeUnusedStreakPayment(_ payment: UnusedStreakPayment) {
        // A final answer that came while the buyer read that the payment waits still has to be read.
        unusedStreakPayments.removeAll { $0 == payment }
        guard payment.reason.isFinal else {
            defaults.set(waitingPaymentsRead + [String(payment.id)], forKey: Self.waitingPaymentsReadKey)
            return
        }
        Task {
            for await result in Transaction.unfinished {
                guard case let .verified(transaction) = result, transaction.id == payment.id else { continue }
                await transaction.finish()
            }
        }
    }
}

// MARK: - Notices about streak payments

extension PaeoniaStoreKitService {
    private static let waitingPaymentsReadKey = "paeonia.streak.waitingPaymentsRead.v1"

    /// The App Store transactions whose buyer has read that they wait for a subscription.
    private var waitingPaymentsRead: [String] {
        defaults.stringArray(forKey: Self.waitingPaymentsReadKey) ?? []
    }

    /// Sends a payment again that can still count. `accessReturned` sends it at once. Without it, the last try
    /// must be ten minutes old, because the server counts these with the subscription purchases.
    func resendWaitingStreakPayment(accessReturned: Bool) async {
        if !accessReturned {
            guard let streakPaymentWaitedAt, streakPaymentWaitedAt < .now.addingTimeInterval(-600) else { return }
        }
        await recoverPendingStreakRestores()
    }

    private func tellBuyer(about payment: UnusedStreakPayment) {
        unusedStreakPayments.removeAll { $0.id == payment.id }
        guard payment.reason.isFinal || !waitingPaymentsRead.contains(String(payment.id)) else { return }
        unusedStreakPayments.append(payment)
    }
}

// MARK: - Transaction listener

extension PaeoniaStoreKitService {
    /// Without the wait, a tap while the backlog is still being confirmed comes
    /// back as cancelled and nothing appears.
    private func purchaseAfterUnfinishedTransactions(
        _ product: Product,
        token: UUID
    ) async throws -> Product.PurchaseResult {
        await unfinishedTransactionsTask?.value
        return try await product.purchase(options: [.appAccountToken(token)])
    }

    private func startTransactionListener() {
        unfinishedTransactionsTask?.cancel()
        transactionUpdatesTask?.cancel()
        let unfinished = Task { [weak self] in
            for await result in Transaction.unfinished {
                guard let self, !Task.isCancelled else {
                    return
                }
                await self.processTransactionUpdate(result)
            }
        }
        unfinishedTransactionsTask = unfinished
        transactionUpdatesTask = Task { [weak self] in
            await unfinished.value
            for await result in Transaction.updates {
                guard let self, !Task.isCancelled else {
                    return
                }
                await self.processTransactionUpdate(result)
            }
        }
    }

    private func processTransactionUpdate(_ result: VerificationResult<Transaction>) async {
        guard case let .verified(transaction) = result else {
            return
        }

        // An expired subscription period grants nothing, and Apple's server
        // notifications already told the backend about it. Confirming each one
        // with Apple would hold up the payment sheet for a second per renewal.
        if PaeoniaSubscriptionProductID(rawValue: transaction.productID) != nil,
           let expirationDate = transaction.expirationDate,
           expirationDate < .now {
            await transaction.finish()
            return
        }

        let buyer = userID
        let token: UUID
        do {
            token = try await configuredAppAccountToken()
        } catch {
            // Nothing was sent, as on a cold start without a connection, so a streak payment still waits.
            if userID == buyer, PaeoniaConsumableProductID(rawValue: transaction.productID) != nil {
                streakPaymentWaitedAt = .now
            }
            return
        }
        // One that names no account must not go to whoever happens to be signed in when it arrives.
        guard transaction.appAccountToken == token else {
            return
        }

        do {
            if PaeoniaSubscriptionProductID(rawValue: transaction.productID) != nil {
                try await confirm(
                    transaction: transaction,
                    jwsRepresentation: result.jwsRepresentation,
                    priceDisplay: productDisplayPrice(for: transaction.productID)
                )
                await transaction.finish()
                NotificationCenter.default.post(name: .paeoniaSubscriptionDidUpdate, object: nil)
            } else if PaeoniaConsumableProductID(rawValue: transaction.productID) != nil {
                _ = try await confirmStreakRestore(
                    transaction: transaction,
                    jwsRepresentation: result.jwsRepresentation
                )
                await transaction.finish()
            }
        } catch {
            // Keep the transaction unfinished so it can be retried on the next launch.
        }
    }

}

// MARK: - Server confirmation

extension PaeoniaStoreKitService {
    /// Apple has charged the user by the time this runs. Any failure that is not
    /// already specific becomes `.serverConfirmationFailed`, so the paywall can
    /// say the payment went through and point to Restore.
    private func confirmPaidPurchase(
        transaction: Transaction,
        jwsRepresentation: String,
        priceDisplay: String?
    ) async throws {
        do {
            try await confirm(
                transaction: transaction,
                jwsRepresentation: jwsRepresentation,
                priceDisplay: priceDisplay
            )
        } catch let error as PaeoniaPurchaseError {
            throw error
        } catch {
            throw PaeoniaPurchaseError.serverConfirmationFailed(nil, failure: PaeoniaFailure(error))
        }
    }

    private func configuredAppAccountToken() async throws -> UUID {
        guard let userID else {
            throw PaeoniaPurchaseError.userNotConfigured
        }

        if let appAccountToken {
            return appAccountToken
        }

        let client = try clientProvider.client()
        let tokenString: String = try await client.mutation(
            "access:get_or_create_app_account_token",
            args: ["p_user_id": userID]
        )

        guard let token = UUID(uuidString: tokenString) else {
            throw PaeoniaPurchaseError.invalidUserID
        }

        // A sign-out or account switch during the request must not hand the old
        // account's token to the new one.
        guard self.userID == userID else {
            throw PaeoniaPurchaseError.userNotConfigured
        }

        appAccountToken = token
        return token
    }

    /// The id that shows the server that a purchase naming no account was signed for this phone. Nil
    /// for one that names an account, and for one that someone else shares with this person.
    static func deviceVerificationID(toClaim transaction: Transaction) -> UUID? {
        guard transaction.appAccountToken == nil, transaction.ownershipType == .purchased else { return nil }
        return AppStore.deviceVerificationID
    }

    func productDisplayPrice(for productID: String) -> String? {
        products.first { $0.id == productID }?.displayPrice
    }

    @discardableResult
    private func confirm(
        transaction: Transaction,
        jwsRepresentation: String,
        priceDisplay: String?,
        deviceVerificationID: UUID? = nil
    ) async throws -> PaeoniaStoreKitUploadResponse {
        do {
            return try await upload(
                transaction: transaction,
                jwsRepresentation: jwsRepresentation,
                priceDisplay: priceDisplay,
                deviceVerificationID: deviceVerificationID
            )
        } catch let error as PaeoniaConvexError {
            throw Self.purchaseError(from: error)
        }
    }

    /// Sends a subscription to the server, with the server's own error when it says no.
    func upload(
        transaction: Transaction,
        jwsRepresentation: String,
        priceDisplay: String?,
        deviceVerificationID: UUID?
    ) async throws -> PaeoniaStoreKitUploadResponse {
        let request = PaeoniaStoreKitUploadRequest(
            jws: jwsRepresentation,
            transactionId: String(transaction.id),
            originalTransactionId: String(transaction.originalID),
            productId: transaction.productID,
            environment: environmentName(for: transaction),
            priceDisplay: priceDisplay,
            deviceVerificationId: deviceVerificationID?.uuidString
        )
        return try await clientProvider.client().action("access:verify_purchase", args: request)
    }

    private func confirmStreakRestore(
        transaction: Transaction,
        jwsRepresentation: String
    ) async throws -> Int {
        let buyer = userID
        do {
            let client = try clientProvider.client()
            let request = PaeoniaStreakRestoreUploadRequest(
                jws: jwsRepresentation,
                transactionId: String(transaction.id),
                originalTransactionId: String(transaction.originalID),
                productId: transaction.productID,
                environment: environmentName(for: transaction)
            )

            let response: PaeoniaStreakRestoreUploadResponse = try await client.action(
                "access:redeem_streak_restore",
                args: request
            )

            unusedStreakPayments.removeAll { $0.id == transaction.id }
            streakPaymentWaitedAt = nil
            return response.restoredCount
        } catch {
            let failure = Self.streakRestoreConfirmationError(from: error)
            // Someone who signed in meanwhile never reads it, and never sends it.
            guard userID == buyer else { throw failure }
            if case .serverConfirmationFailed = failure {
                streakPaymentWaitedAt = .now
            } else {
                streakPaymentWaitedAt = nil
            }
            // It stays unfinished until the notice is closed.
            if let reason = Self.reasonPaymentWasUnused(error) {
                tellBuyer(about: UnusedStreakPayment(id: transaction.id, reason: reason))
            }
            throw failure
        }
    }

    /// Apple has charged by the time a streak restore is confirmed. Any failure
    /// that is not already specific, such as a lost connection, becomes
    /// `.serverConfirmationFailed`, so the sheet says the payment is waiting
    /// instead of offering to buy again.
    static func streakRestoreConfirmationError(from error: any Error) -> PaeoniaPurchaseError {
        if let error = error as? PaeoniaPurchaseError { return error }
        guard let error = error as? PaeoniaConvexError else {
            return .serverConfirmationFailed(nil, failure: PaeoniaFailure(error))
        }
        return streakRestoreError(from: error)
    }

    /// A payment that waits, for a subscription or for the end of the free save day, counts as
    /// `.serverConfirmationFailed`, so nobody sells a second one.
    private static func streakRestoreError(from error: PaeoniaConvexError) -> PaeoniaPurchaseError {
        if let reason = reasonPaymentWasUnused(error), reason.isFinal { return .streakPaymentUnused(reason) }
        return purchaseError(from: error)
    }

    private static func reasonPaymentWasUnused(_ error: any Error) -> UnusedStreakPayment.Reason? {
        guard case let .server(code, message) = error as? PaeoniaConvexError,
              code == ErrorCode.noStreakToRestore || code == ErrorCode.noEntitledCouple else { return nil }
        return UnusedStreakPayment.Reason(rawValue: message)
    }

    private static func purchaseError(from error: PaeoniaConvexError) -> PaeoniaPurchaseError {
        if case let .server(code, _) = error, code == ErrorCode.purchaseLinkedToAnotherAccount {
            return .purchaseLinkedToAnotherAccount
        }

        return .serverConfirmationFailed(confirmationFailureReason(from: error))
    }

    private func environmentName(for transaction: Transaction) -> String {
        if transaction.environment == .xcode {
            "xcode"
        } else if transaction.environment == .sandbox {
            "sandbox"
        } else {
            "production"
        }
    }

    /// Codes the `access:verify_purchase` and `access:redeem_streak_restore`
    /// actions fail with. The message is the verifier's own reason text, kept
    /// only for diagnostics.
    private enum ErrorCode {
        static let purchaseLinkedToAnotherAccount = "purchase_linked_to_another_account"
        static let noStreakToRestore = "no_streak_to_restore"
        static let noEntitledCouple = "no_entitled_couple"
    }

    private static func confirmationFailureReason(from error: PaeoniaConvexError) -> String {
        switch error {
        case let .server(code, message):
            if !message.isEmpty {
                return message
            }
            return "Purchase verifier returned \(code ?? "an error")."
        case let .http(status, body):
            let trimmedBody = body.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmedBody.isEmpty else {
                return "Purchase verifier returned HTTP \(status)."
            }

            return "Purchase verifier returned HTTP \(status): \(trimmedBody)"
        case .notAuthenticated:
            return "Purchase verifier needs a signed-in user."
        }
    }
}
