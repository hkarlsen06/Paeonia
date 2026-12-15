import Foundation
import Synchronization

/// Background deliveries need the local account id. Display names belong only
/// to the signed-in app process, never to shared defaults or an extension.
nonisolated final class WidgetSyncIdentityStore: Sendable {
    static let shared = WidgetSyncIdentityStore()

    private enum Key {
        static let userID = WidgetProjectionApproval.ownerKey
        static let currentName = "paeonia.widgetSync.currentDisplayName"
        static let partnerName = "paeonia.widgetSync.partnerDisplayName"
    }

    private let state: Mutex<State>

    private struct State: @unchecked Sendable {
        let defaults: UserDefaults
        var identity: WidgetSyncIdentity?
        let container: URL?
    }

    init(defaults: UserDefaults? = nil) {
        let shared = defaults ?? UserDefaults(suiteName: PaeoniaAppGroup.identifier) ?? .standard
        CallPartnerCache.removeLegacyNames(in: shared)
        shared.removeObject(forKey: Key.currentName)
        shared.removeObject(forKey: Key.partnerName)
        state = Mutex(State(defaults: shared, container: defaults == nil ? PaeoniaAppGroup.containerURL : nil))
    }

    func save(_ identity: WidgetSyncIdentity) {
        state.withLock { state in
            let previous = state.defaults.string(forKey: Key.userID)
            if let container = state.container {
                // An approved login can already have rotated the projection key
                // before the root view updates the background sync identity.
                if let previous, previous != identity.currentUserID?.uuidString,
                   (try? WidgetProjectionApproval.read(in: container))?.belongs(to: identity.currentUserID) != true {
                    _ = WidgetPreviewFiles.removeWidgetVisibleFiles(in: container, fileManager: .default)
                }
                if identity.currentUserID != nil {
                    _ = try? WidgetProjectionKeychain.previews(in: container).forWriting()
                }
            }
            state.defaults.set(identity.currentUserID?.uuidString, forKey: Key.userID)
            state.identity = identity.currentUserID == nil ? nil : identity
        }
    }

    func load() -> WidgetSyncIdentity {
        state.withLock { state in
            let userID = state.defaults.string(forKey: Key.userID).flatMap(UUID.init(uuidString:))
            if let identity = state.identity, identity.currentUserID == userID { return identity }
            return WidgetSyncIdentity(currentUserID: userID, currentDisplayName: nil, partnerDisplayName: nil)
        }
    }

    func clear() {
        state.withLock { state in
            state.identity = nil
            state.defaults.removeObject(forKey: Key.userID)
        }
    }
}
