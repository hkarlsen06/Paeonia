import Foundation

/// The partner's code saved by someone who joins their partner. While one is saved, the
/// join screen takes the place of the paywall and the invite screen.
nonisolated struct PendingJoinInvite: Equatable, Sendable {
    /// Normalized.
    let code: String
    /// The server turned the code down. The person still joins their partner, so the join
    /// screen asks for a new code, and this one is never checked again.
    private(set) var refusal: PairingCodeRefusal?

    /// Nil for text that is not a code.
    init?(code: String) {
        guard let normalized = try? PairingInviteCode.normalized(code) else {
            return nil
        }
        self.code = normalized
    }

    func refused(_ refusal: PairingCodeRefusal) -> PendingJoinInvite {
        var refused = self
        refused.refusal = refusal
        return refused
    }
}

final class UserDefaultsPairingJoinInviteStore {
    static let shared = UserDefaultsPairingJoinInviteStore()

    /// A saved code can be no older than the invite it came from, so an older one cannot
    /// work anymore.
    nonisolated static let maximumAge = TimeInterval(PairingInviteCode.lifetimeDays) * 24 * 60 * 60

    private let defaults: UserDefaults
    private let now: () -> Date
    private let key = "paeonia.pairing.pendingJoinInviteCode"
    private let savedAtKey = "paeonia.pairing.pendingJoinInviteCodeSavedAt"
    private let refusalKey = "paeonia.pairing.pendingJoinInviteRefusal"

    init(defaults: UserDefaults = .standard, now: @escaping () -> Date = Date.init) {
        self.defaults = defaults
        self.now = now
    }

    /// A refused code is kept whatever its age, because it is never checked again and
    /// only says the person is joining.
    func loadInvite() -> PendingJoinInvite? {
        guard let invite = defaults.string(forKey: key).flatMap(PendingJoinInvite.init(code:)) else {
            clearInvite()
            return nil
        }

        if let refusal = defaults.string(forKey: refusalKey).flatMap(PairingCodeRefusal.init(rawValue:)) {
            return invite.refused(refusal)
        }

        guard let savedAt = defaults.object(forKey: savedAtKey) as? Date,
              now().timeIntervalSince(savedAt) <= Self.maximumAge
        else {
            clearInvite()
            return nil
        }

        return invite
    }

    func saveInvite(_ invite: PendingJoinInvite) {
        if defaults.string(forKey: key) != invite.code {
            defaults.set(invite.code, forKey: key)
            defaults.set(now(), forKey: savedAtKey)
        }
        defaults.set(invite.refusal?.rawValue, forKey: refusalKey)
    }

    func clearInvite() {
        defaults.removeObject(forKey: key)
        defaults.removeObject(forKey: savedAtKey)
        defaults.removeObject(forKey: refusalKey)
    }
}
