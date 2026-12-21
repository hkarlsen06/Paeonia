import CryptoKit
import Foundation

/// Remember only a decision to hide the toolbar face. A different couple never
/// inherits it, and no photo, activity or last-seen time goes in defaults.
struct PresenceAvatarVisibility {
    private let defaults: UserDefaults
    private let key = "paeonia.presence.hiddenAvatar.v1"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func isHidden(for coupleID: UUID) -> Bool {
        defaults.data(forKey: key) == identifier(coupleID)
    }

    func setHidden(_ hidden: Bool, for coupleID: UUID) {
        if hidden {
            defaults.set(identifier(coupleID), forKey: key)
        } else if isHidden(for: coupleID) {
            clear()
        }
    }

    func clear() {
        defaults.removeObject(forKey: key)
    }

    private func identifier(_ coupleID: UUID) -> Data {
        Data(SHA256.hash(data: Data(coupleID.uuidString.utf8)))
    }
}
