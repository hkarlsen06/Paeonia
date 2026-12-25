import CryptoKit
import Foundation

/// What this phone remembers about its own claims (`SubscriptionClaims`), so a relaunch does not
/// start over. It holds hashes, so UserDefaults has neither the account ID nor the purchase in plain
/// text, and sign-out keeps it, because a refusal still stands for whoever signs in again.
nonisolated struct SubscriptionClaimNotes {
    /// The server lets an account verify five purchases at once and ten an hour (`purchaseVerify`), and
    /// Restore Purchases needs the same allowance. Two an hour leaves three for a person who taps
    /// Restore at that moment, and still gets past one bad connection.
    static let claimsPerHour = 2
    private static let hour: TimeInterval = 60 * 60
    private static let keptRefusals = 20

    private struct Saved: Codable {
        struct Claim: Codable {
            let account: String
            let date: Date
        }

        var claims: [Claim] = []
        var refusals: [String] = []
    }

    private let defaults: UserDefaults
    private let key = "paeonia.subscription.claims.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func allowClaim(by account: UUID, of purchase: UInt64, now: Date) -> Bool {
        let saved = load()
        let recent = saved.claims.count { $0.account == Self.hash(account) && Self.isRecent($0.date, now) }
        return recent < Self.claimsPerHour && !saved.refusals.contains(Self.hash(account, purchase))
    }

    func noteClaim(by account: UUID, now: Date) {
        var saved = load()
        saved.claims.removeAll { !Self.isRecent($0.date, now) }
        saved.claims.append(.init(account: Self.hash(account), date: now))
        save(saved)
    }

    func noteRefusal(to account: UUID, of purchase: UInt64) {
        var saved = load()
        saved.refusals = (saved.refusals + [Self.hash(account, purchase)]).suffix(Self.keptRefusals)
        save(saved)
    }

    /// Counts a date ahead of now too, so setting the clock back gives no extra claims.
    private static func isRecent(_ date: Date, _ now: Date) -> Bool {
        abs(now.timeIntervalSince(date)) < hour
    }

    private static func hash(_ account: UUID, _ purchase: UInt64? = nil) -> String {
        let text = account.uuidString.lowercased() + (purchase.map { ".\($0)" } ?? "")
        return SHA256.hash(data: Data(text.utf8)).paeoniaHexString
    }

    private func load() -> Saved {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(Saved.self, from: $0) } ?? Saved()
    }

    private func save(_ saved: Saved) {
        defaults.set(try? JSONEncoder().encode(saved), forKey: key)
    }
}
