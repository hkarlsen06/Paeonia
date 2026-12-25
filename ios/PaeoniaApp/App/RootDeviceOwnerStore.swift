import Foundation

/// Remembers whose data is on this phone. A session can end without an
/// explicit sign-out (it expires, or is ended on another device) while the
/// app is closed. The next launch finds nobody signed in and removes that
/// person's data the way a sign-out would. If someone else's data is still
/// here when a session starts, the root clears it first.
protocol RootDeviceOwnerStoring: AnyObject {
    /// Setting anyone but the same person also clears `unsavedCoupleID`.
    var ownerUserID: String? { get set }
    /// The couple the server named when the app asked, while the access state saved on this phone is
    /// from before that. The live feed saves the state a little later. Until then a saved state that
    /// shows no relationship, or an ended one, says nothing about how this couple stands.
    var unsavedCoupleID: UUID? { get set }
}

final class UserDefaultsRootDeviceOwnerStore: RootDeviceOwnerStoring {
    private let defaults: UserDefaults
    private let key = "paeonia.root.deviceOwnerUserID"
    private let unsavedCoupleKey = "paeonia.root.unsavedCoupleID"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var ownerUserID: String? {
        get { defaults.string(forKey: key) }
        set {
            if !isSamePerson(ownerUserID, newValue) { unsavedCoupleID = nil }
            defaults.set(newValue, forKey: key)
        }
    }

    var unsavedCoupleID: UUID? {
        get { defaults.string(forKey: unsavedCoupleKey).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: unsavedCoupleKey) }
    }
}

final class InMemoryRootDeviceOwnerStore: RootDeviceOwnerStoring {
    var ownerUserID: String? {
        didSet {
            if !isSamePerson(oldValue, ownerUserID) { unsavedCoupleID = nil }
        }
    }
    var unsavedCoupleID: UUID?

    init(ownerUserID: String? = nil) {
        self.ownerUserID = ownerUserID
    }
}

private func isSamePerson(_ lhs: String?, _ rhs: String?) -> Bool {
    guard let lhs, let rhs else { return false }
    return AuthUserIdentity.matches(lhs, rhs)
}
