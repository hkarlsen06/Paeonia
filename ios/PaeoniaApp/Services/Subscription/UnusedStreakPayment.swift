import Foundation

/// A streak payment that will never be used. The App Store transaction stays unfinished until the buyer has
/// read why, so the notice also comes after the app was closed in between.
nonisolated struct UnusedStreakPayment: Identifiable, Equatable, Sendable {
    /// The App Store transaction.
    let id: UInt64
    let reason: Reason

    /// The raw value is the server's message for it (`UNUSABLE_STREAK_PAYMENT` in the backend). Any other
    /// failure leaves the payment waiting.
    enum Reason: String, CaseIterable, Sendable {
        case streakGone = "This payment's streak can no longer be restored"
        case tooLate = "This payment came after the time to restore the streak"
        case alreadyBack = "This payment's streak was already restored"
        case otherRelationship = "This payment was for another relationship"
        case refunded = "Apple refunded this streak restore"
    }
}
