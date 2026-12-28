import Foundation

/// A streak payment that brought nothing back. The buyer reads why once. The App Store transaction stays
/// unfinished until then, so the notice also comes after the app was closed in between.
nonisolated struct UnusedStreakPayment: Identifiable, Equatable, Sendable {
    /// The App Store transaction.
    let id: UInt64
    let reason: Reason

    /// The raw value is the server's message for it (`UNUSABLE_STREAK_PAYMENT` in the backend, and the one for
    /// a couple without a subscription). Any other failure leaves the payment waiting without a notice.
    enum Reason: String, CaseIterable, Sendable {
        case streakGone = "This payment's streak can no longer be restored"
        case tooLate = "This payment came after the time to restore the streak"
        case alreadyBack = "This payment's streak was already restored"
        case otherRelationship = "This payment was for another relationship"
        case refunded = "Apple refunded this streak restore"
        /// It counts once the couple has a subscription again, so it stays unfinished after the notice too.
        case needsSubscription = "No entitled couple for this user"

        var isFinal: Bool { self != .needsSubscription }
    }
}
