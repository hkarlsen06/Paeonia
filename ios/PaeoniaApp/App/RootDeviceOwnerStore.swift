import Foundation

/// Remembers whose data is on this phone. A session can end without an
/// explicit sign-out (it expires, or is ended on another device) while the
/// app is closed. The next launch finds nobody signed in and removes that
/// person's data the way a sign-out would. If someone else's data is still
/// here when a session starts, the root clears it first.
protocol RootDeviceOwnerStoring: AnyObject {
    /// Setting anyone but the same person also clears the couples below.
    var ownerUserID: String? { get set }
    /// The couple the server named when the app asked, while the access state saved on this phone is
    /// from before that. The live feed saves the state a little later. Until then a saved state that
    /// shows no relationship, or an ended one, says nothing about how this couple stands.
    var unsavedCoupleID: UUID? { get set }
    /// The couple whose content this phone holds, noted before anything of theirs shows. Drafts don't
    /// say whose they are, so this does. Nil when no couple has opened here since the last one's
    /// content was deleted, and after an update from a build that kept no such note, until the server
    /// or the live feed names a couple.
    var heldCoupleID: UUID? { get set }
    /// The couples whose keys opened here since the last purge, as far as this build knows. The phone's
    /// own list of them (`openedCoupleIDs(ownerUserID:)`) names another one only when an earlier build,
    /// which keeps no notes, ran in between and opened that couple.
    var knownCoupleIDs: Set<UUID> { get set }
}

extension RootDeviceOwnerStoring {
    /// False while this phone still holds the content of another couple than `couple`.
    func canOpen(_ couple: UUID?) -> Bool {
        couple == nil || heldCoupleID == nil || heldCoupleID == couple
    }

    /// The server has named another couple since `couple` was saved or shown here.
    func isOver(_ couple: UUID?) -> Bool {
        guard let couple, let unsavedCoupleID else { return false }
        return couple != unsavedCoupleID
    }
}

final class UserDefaultsRootDeviceOwnerStore: RootDeviceOwnerStoring {
    private let defaults: UserDefaults
    private let key = "paeonia.root.deviceOwnerUserID"
    private let unsavedCoupleKey = "paeonia.root.unsavedCoupleID"
    private let heldCoupleKey = "paeonia.root.heldCoupleID"
    private let knownCouplesKey = "paeonia.root.knownCoupleIDs"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    var ownerUserID: String? {
        get { defaults.string(forKey: key) }
        set {
            if !isSamePerson(ownerUserID, newValue) {
                unsavedCoupleID = nil
                heldCoupleID = nil
                knownCoupleIDs = []
            }
            defaults.set(newValue, forKey: key)
        }
    }

    var unsavedCoupleID: UUID? {
        get { defaults.string(forKey: unsavedCoupleKey).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: unsavedCoupleKey) }
    }

    var heldCoupleID: UUID? {
        get { defaults.string(forKey: heldCoupleKey).flatMap(UUID.init(uuidString:)) }
        set { defaults.set(newValue?.uuidString, forKey: heldCoupleKey) }
    }

    var knownCoupleIDs: Set<UUID> {
        get { Set((defaults.stringArray(forKey: knownCouplesKey) ?? []).compactMap(UUID.init(uuidString:))) }
        set { defaults.set(newValue.map(\.uuidString), forKey: knownCouplesKey) }
    }
}

final class InMemoryRootDeviceOwnerStore: RootDeviceOwnerStoring {
    var ownerUserID: String? {
        didSet {
            if !isSamePerson(oldValue, ownerUserID) {
                unsavedCoupleID = nil
                heldCoupleID = nil
                knownCoupleIDs = []
            }
        }
    }
    var unsavedCoupleID: UUID?
    var heldCoupleID: UUID?
    var knownCoupleIDs: Set<UUID> = []

    init(ownerUserID: String? = nil) {
        self.ownerUserID = ownerUserID
    }
}

private func isSamePerson(_ lhs: String?, _ rhs: String?) -> Bool {
    guard let lhs, let rhs else { return false }
    return AuthUserIdentity.matches(lhs, rhs)
}
