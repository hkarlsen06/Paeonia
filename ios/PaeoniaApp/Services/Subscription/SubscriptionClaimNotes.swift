import CryptoKit
import Foundation

/// When this phone last sent claims (`SubscriptionClaims`), so a relaunch does not start over. It holds
/// a hash of the account ID, so UserDefaults has no account in plain text, and sign-out keeps it,
/// because the server counts for whoever signs in again.
nonisolated struct SubscriptionClaimNotes {
    /// The server lets an account verify five purchases at once and ten an hour (`purchaseVerify`), and
    /// Restore Purchases needs the same allowance. Two an hour leaves three for a person who taps
    /// Restore at that moment, and still gets past one bad connection.
    static let claimsPerHour = 2
    private static let hour: TimeInterval = 60 * 60

    private struct Claim: Codable {
        let account: String
        let date: Date
    }

    private let defaults: UserDefaults
    private let key = "paeonia.subscription.claims.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func allowClaim(by account: UUID, now: Date) -> Bool {
        recentClaims(now).count { $0.account == Self.hash(account) } < Self.claimsPerHour
    }

    func noteClaim(by account: UUID, now: Date) {
        let claims = recentClaims(now) + [Claim(account: Self.hash(account), date: now)]
        defaults.set(try? JSONEncoder().encode(claims), forKey: key)
    }

    /// Counts a date ahead of now too, so setting the clock back gives no extra claims.
    private func recentClaims(_ now: Date) -> [Claim] {
        let claims = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode([Claim].self, from: $0) } ?? []
        return claims.filter { abs(now.timeIntervalSince($0.date)) < Self.hour }
    }

    private static func hash(_ account: UUID) -> String {
        SHA256.hash(data: Data(account.uuidString.lowercased().utf8)).paeoniaHexString
    }
}
