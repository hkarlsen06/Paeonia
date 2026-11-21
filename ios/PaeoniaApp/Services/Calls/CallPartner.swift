import Foundation
@preconcurrency import LiveCommunicationKit
import UIKit

/// The partner as calls name them: the name is what this person calls them (`PartnerName`).
nonisolated struct CallPartner: Equatable, Sendable {
    /// The name for a call iOS makes the app report when it cannot name the partner, such as a
    /// push for a call that already ended from someone who is not the cached partner.
    static let neutralName = "Paeonia"

    let userID: UUID
    let name: String

    var handle: Handle {
        Self.handle(name: name)
    }

    /// The system call UI shows a handle's value and ignores its display name (FB24933340), so
    /// the value is the name the call shows. Recents and Siri hand that name back for a call back.
    static func handle(name: String) -> Handle {
        Handle(type: .generic, value: name, displayName: name)
    }

    /// Whether a call back from Recents or Siri, which hands back the name a call showed, calls
    /// this partner. Their current name does. So does the name the last ring showed for the same
    /// person (`lastRing`), because a ring shows the name its push brought, which can be a
    /// nickname the store has not heard of yet. No other name does.
    func answersCallBack(to handleValue: String, lastRing: CallPartner?) -> Bool {
        handleValue == name || (lastRing?.userID == userID && lastRing?.name == handleValue)
    }

    /// The handle for a ring. The caller is named only when they are the cached partner, because
    /// the store cannot be read on a locked phone and the report cannot wait for it, and a phone
    /// that signed out has no cache and shows no name from a late push. The name the push
    /// brought comes first, since it is what this person calls the caller right now, and the
    /// cache takes it.
    static func handle(for ring: IncomingRing) -> Handle {
        guard let partner = cached, partner.userID == ring.callerUserID else {
            return handle(name: neutralName)
        }
        let shown = CallPartner(userID: partner.userID, name: ring.callerName ?? partner.name)
        if shown != partner { cache(shown) }
        rememberRing(shown)
        return shown.handle
    }

    /// The partner from the local store, or nil when signed out or unpaired. A locked phone
    /// cannot read the store, so it gets the partner from the last read instead (`cached`).
    @MainActor
    static func current() async -> CallPartner? {
        guard UIApplication.shared.isProtectedDataAvailable else {
            return cached
        }
        let partner = await fromStore()
        cache(partner)
        return partner
    }

    @MainActor
    private static func fromStore() async -> CallPartner? {
        guard let ownerUserID = WidgetSyncIdentityStore.shared.load().currentUserID else {
            return nil
        }
        let store = SwiftDataAccessSyncSnapshotRepository(container: PaeoniaLocalStore.shared.container)
        return CallPartner(relationship: try? await store.load(ownerUserID: ownerUserID)?.relationshipState)
    }
}

nonisolated extension CallPartner {
    /// The partner in a relationship as the server last described it, or nil without a partner.
    /// In an extension, so the struct keeps its memberwise initializer.
    init?(relationship: RemoteRelationshipState?) {
        guard let relationship, let partnerUserID = relationship.partnerUserID else { return nil }
        self.init(userID: partnerUserID, name: relationship.partnerName.displayOrFallback)
    }
}

/// The partner as this phone last knew them, so a call can ring with their name on a locked
/// phone. Every unlocked read of the store writes it (`current()`), and so does every save of
/// the access snapshot (`SwiftDataAccessSyncSnapshotRepository.save`), so a nickname saved on
/// this phone is here at once. A ring's push updates the name (`handle(for:)`). UserDefaults
/// stays readable after the first unlock. The privacy purge clears it.
///
/// `lastRing` is the partner as the last ring named them, which Recents hands back for a call
/// back. Only a ring writes it, so a read of a store that has not synced the new nickname yet
/// cannot replace it. Clearing the cache clears it too.
nonisolated extension CallPartner {
    private static let cacheKey = "paeonia.calls.partner"
    private static let lastRingKey = "paeonia.calls.lastRing"
    private static let userIDKey = "user_id"
    private static let nameKey = "name"

    static var cached: CallPartner? {
        stored(forKey: cacheKey)
    }

    static var lastRing: CallPartner? {
        stored(forKey: lastRingKey)
    }

    private static func stored(forKey key: String) -> CallPartner? {
        guard let stored = UserDefaults.standard.dictionary(forKey: key),
              let userID = (stored[userIDKey] as? String).flatMap(UUID.init(uuidString:)),
              let name = stored[nameKey] as? String
        else {
            return nil
        }
        return CallPartner(userID: userID, name: name)
    }

    static func cache(_ partner: CallPartner?) {
        guard let partner else {
            clearCache()
            return
        }
        store(partner, forKey: cacheKey)
    }

    private static func rememberRing(_ partner: CallPartner) {
        store(partner, forKey: lastRingKey)
    }

    private static func store(_ partner: CallPartner, forKey key: String) {
        UserDefaults.standard.set([userIDKey: partner.userID.uuidString, nameKey: partner.name], forKey: key)
    }

    static func clearCache() {
        UserDefaults.standard.removeObject(forKey: cacheKey)
        UserDefaults.standard.removeObject(forKey: lastRingKey)
    }
}
