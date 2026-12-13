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

    /// The partner's address while their card is in Contacts, so iOS shows the card's photo and
    /// name (`PartnerContact`). Their name otherwise.
    var handle: Handle {
        guard PartnerContact.linkedPartnerID() == userID else { return Self.handle(name: name) }
        return Handle(type: .emailAddress, value: PartnerContact.address(for: userID), displayName: name)
    }

    /// The system call UI shows a handle's value and ignores its display name (FB24933340), so
    /// the value is the name the call shows. Recents and Siri hand that name back for a call back.
    static func handle(name: String) -> Handle {
        Handle(type: .generic, value: name, displayName: name)
    }

    /// Recents can keep the partner's Paeonia address after the card is gone. A ring can also
    /// show a new nickname before this phone has saved it. Both still identify this partner.
    @MainActor
    func answersCallBack(to handle: String?, contactID: String? = nil, lastRing: CallPartner?) async -> Bool {
        if let handle, !handle.isEmpty {
            if handle.caseInsensitiveCompare(PartnerContact.address(for: userID)) == .orderedSame { return true }
            if contactID?.isEmpty != false,
               handle == name || (lastRing?.userID == userID && lastRing?.name == handle) {
                return true
            }
        }
        return await PartnerContact.matchesCallBack(userID: userID, contactID: contactID, handle: handle)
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
/// this phone is here at once. A ring's push updates the name (`handle(for:)`). It lives in the
/// App Group's defaults (`CallPartnerCache`), where the Siri call handler reads it too. The
/// privacy purge clears it.
///
/// `lastRing` is the partner as the last ring named them, which Recents hands back for a call
/// back. Only a ring writes it, so a read of a store that has not synced the new nickname yet
/// cannot replace it. Clearing the cache clears it too.
nonisolated extension CallPartner {
    static var cached: CallPartner? {
        CallPartner(CallPartnerCache.read(.partner))
    }

    static var lastRing: CallPartner? {
        CallPartner(CallPartnerCache.read(.lastRing))
    }

    private init?(_ entry: CallPartnerCache.Entry?) {
        guard let entry else { return nil }
        self.init(userID: entry.userID, name: entry.name)
    }

    private var cacheEntry: CallPartnerCache.Entry {
        CallPartnerCache.Entry(userID: userID, name: name)
    }

    static func cache(_ partner: CallPartner?) {
        guard let partner else {
            clearCache()
            return
        }
        CallPartnerCache.write(partner.cacheEntry, to: .partner)
    }

    private static func rememberRing(_ partner: CallPartner) {
        CallPartnerCache.write(partner.cacheEntry, to: .lastRing)
    }

    static func clearCache() {
        CallPartnerCache.clear()
    }
}
