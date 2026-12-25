import CryptoKit
import Foundation

/// Remembers which free save of a broken streak this phone has celebrated for one user, so
/// each one shows once. The key holds a hash of the user ID, so UserDefaults does not store
/// the account ID in plain text.
nonisolated struct StreakMilestoneStore {
    private static let saveKeyPrefix = "paeonia.streak.celebratedSave.v1."

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    /// True the first time this phone claims the free save made on `day` (`yyyy-MM-dd`).
    /// Callers claim it only when they are about to show it.
    func claimSave(on day: String, userID: UUID) -> Bool {
        let digest = SHA256.hash(data: Data(userID.uuidString.lowercased().utf8))
        let key = Self.saveKeyPrefix + digest.paeoniaHexString
        guard defaults.string(forKey: key) != day else { return false }
        defaults.set(day, forKey: key)
        return true
    }
}
