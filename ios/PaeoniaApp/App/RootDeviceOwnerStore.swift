import Foundation

/// Remembers whose data is on this phone. A session can end without an
/// explicit sign-out (it expires, or is ended on another device) while the
/// app is closed. The next launch finds nobody signed in and removes that
/// person's data the way a sign-out would. If someone else's data is still
/// here when a session starts, the root clears it first.
protocol RootDeviceOwnerStoring: AnyObject {
    var ownerUserID: String? { get set }
}

final class UserDefaultsRootDeviceOwnerStore: RootDeviceOwnerStoring {
    private let defaults: UserDefaults
    private let key = "paeonia.root.deviceOwnerUserID"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var ownerUserID: String? {
        get { defaults.string(forKey: key) }
        set { defaults.set(newValue, forKey: key) }
    }
}

final class InMemoryRootDeviceOwnerStore: RootDeviceOwnerStoring {
    var ownerUserID: String?

    init(ownerUserID: String? = nil) {
        self.ownerUserID = ownerUserID
    }
}
