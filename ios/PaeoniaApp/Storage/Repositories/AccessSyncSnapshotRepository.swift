import Foundation
import SwiftData

nonisolated struct AccessSyncSnapshot: Equatable, Sendable {
    let ownerUserID: UUID
    let userEntitlement: RemoteUserEntitlement?
    let coupleEntitlement: RemoteCoupleEntitlement?
    let relationshipState: RemoteRelationshipState?
    let restoreRequest: RemoteRestoreRequest?
    /// Paeonia banned this account. The other fields are then empty.
    let isBanned: Bool
    let refreshedAt: Date

    init(
        ownerUserID: UUID,
        userEntitlement: RemoteUserEntitlement?,
        coupleEntitlement: RemoteCoupleEntitlement?,
        relationshipState: RemoteRelationshipState?,
        restoreRequest: RemoteRestoreRequest? = nil,
        isBanned: Bool = false,
        refreshedAt: Date = Date()
    ) {
        self.ownerUserID = ownerUserID
        self.userEntitlement = userEntitlement
        self.coupleEntitlement = coupleEntitlement
        self.relationshipState = relationshipState
        self.restoreRequest = restoreRequest
        self.isBanned = isBanned
        self.refreshedAt = refreshedAt
    }
}

protocol AccessSyncSnapshotPersisting: Actor {
    func save(_ snapshot: AccessSyncSnapshot) async throws
    func load(ownerUserID: UUID) async throws -> AccessSyncSnapshot?
    /// The couples whose keys opened on this phone since a purge last ran.
    func openedCoupleIDs(ownerUserID: UUID) async throws -> Set<UUID>
}

extension AccessSyncSnapshotPersisting {
    func openedCoupleIDs(ownerUserID _: UUID) -> Set<UUID> { [] }

    /// Changes the date in the current relationship. Right after a pairing the saved one can still be
    /// an earlier relationship that ended. The date isn't that one's, and saving it again would tell
    /// Root that the couple is over.
    func replaceRelationshipStartedOn(
        ownerUserID: UUID,
        startedOn: String,
        refreshedAt: Date
    ) async throws {
        guard let existing = try await load(ownerUserID: ownerUserID),
              var relationshipState = existing.relationshipState, relationshipState.isActiveRelationship
        else {
            return
        }

        relationshipState.startedOn = startedOn
        try await save(
            AccessSyncSnapshot(
                ownerUserID: ownerUserID,
                userEntitlement: existing.userEntitlement,
                coupleEntitlement: existing.coupleEntitlement,
                relationshipState: relationshipState,
                restoreRequest: existing.restoreRequest,
                isBanned: existing.isBanned,
                refreshedAt: refreshedAt
            )
        )
    }
}

actor SwiftDataAccessSyncSnapshotRepository: AccessSyncSnapshotPersisting {
    private let container: ModelContainer
    private let profilePhotoCache: (any MediaCacheEvicting)?
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(
        container: ModelContainer,
        profilePhotoCache: (any MediaCacheEvicting)? = ProfilePhotoImageService.shared
    ) {
        self.container = container
        self.profilePhotoCache = profilePhotoCache
    }

    func save(_ snapshot: AccessSyncSnapshot) async throws {
        // Before the save, so if the app ends in between, the next save still sees the old photo.
        if let replacedPartnerPhoto = try replacedPartnerPhotoID(by: snapshot) {
            await profilePhotoCache?.evict(mediaAssetIDs: [replacedPartnerPhoto])
        }
        let context = ModelContext(container)
        let localSnapshot: LocalAccessSyncSnapshot

        if let existingSnapshot = try fetchSnapshot(ownerUserID: snapshot.ownerUserID, in: context) {
            localSnapshot = existingSnapshot
        } else {
            localSnapshot = LocalAccessSyncSnapshot(ownerUserID: snapshot.ownerUserID)
            context.insert(localSnapshot)
        }

        localSnapshot.userEntitlementData = try encode(snapshot.userEntitlement)
        localSnapshot.coupleEntitlementData = try encode(snapshot.coupleEntitlement)
        localSnapshot.relationshipStateData = try encode(snapshot.relationshipState)
        localSnapshot.restoreRequestData = try encode(snapshot.restoreRequest)
        localSnapshot.isBanned = snapshot.isBanned
        localSnapshot.refreshedAt = snapshot.refreshedAt

        try context.save()
        // A call that rings a locked phone cannot read this store, so the partner's name, such
        // as a nickname just saved, also goes where it can.
        CallPartner.cache(CallPartner(relationship: snapshot.relationshipState))
        LocalStoreChanges.post(.access, ownerUserID: snapshot.ownerUserID)
    }

    /// The partner's photo that `snapshot` replaces or removes. Its cached copy leaves this
    /// phone when the change arrives. Losing the relationship is left to the privacy purge.
    /// Another repository on the same store may have saved a newer photo since `snapshot`
    /// was read, so this is a guess, and an evicted photo still shown downloads again.
    private func replacedPartnerPhotoID(by snapshot: AccessSyncSnapshot) throws -> UUID? {
        guard let relationshipState = snapshot.relationshipState,
              let previous = try load(ownerUserID: snapshot.ownerUserID)?.relationshipState?
                  .partnerProfilePhotoAssetID,
              previous != relationshipState.partnerProfilePhotoAssetID
        else {
            return nil
        }
        return previous
    }

    func load(ownerUserID: UUID) throws -> AccessSyncSnapshot? {
        let context = ModelContext(container)

        guard let snapshot = try fetchSnapshot(ownerUserID: ownerUserID, in: context) else {
            return nil
        }

        return AccessSyncSnapshot(
            ownerUserID: snapshot.ownerUserID,
            userEntitlement: try decode(
                RemoteUserEntitlement.self,
                from: snapshot.userEntitlementData
            ),
            coupleEntitlement: try decode(
                RemoteCoupleEntitlement.self,
                from: snapshot.coupleEntitlementData
            ),
            relationshipState: try decode(
                RemoteRelationshipState.self,
                from: snapshot.relationshipStateData
            ),
            restoreRequest: try decode(
                RemoteRestoreRequest.self,
                from: snapshot.restoreRequestData
            ),
            isBanned: snapshot.isBanned,
            refreshedAt: snapshot.refreshedAt
        )
    }

    /// A couple's keys open only after `HistoryRefresh` left its receipt, which is one of these rows.
    func openedCoupleIDs(ownerUserID: UUID) throws -> Set<UUID> {
        let couple = SyncScopeKind.couple.rawValue
        let rows = try ModelContext(container).fetch(FetchDescriptor<LocalSyncState>(
            predicate: #Predicate { $0.ownerUserID == ownerUserID && $0.scopeKindRawValue == couple }
        ))
        return Set(rows.compactMap(\.scopeID))
    }

    private func fetchSnapshot(
        ownerUserID: UUID,
        in context: ModelContext
    ) throws -> LocalAccessSyncSnapshot? {
        var descriptor = FetchDescriptor<LocalAccessSyncSnapshot>(
            predicate: #Predicate { snapshot in
                snapshot.ownerUserID == ownerUserID
            }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    private func encode<Value: Encodable>(_ value: Value?) throws -> Data? {
        guard let value else {
            return nil
        }

        return try encoder.encode(value)
    }

    private func decode<Value: Decodable>(
        _ type: Value.Type,
        from data: Data?
    ) throws -> Value? {
        guard let data else {
            return nil
        }

        return try decoder.decode(type, from: data)
    }
}

actor InMemoryAccessSyncSnapshotRepository: AccessSyncSnapshotPersisting {
    private var snapshots: [UUID: AccessSyncSnapshot] = [:]

    func save(_ snapshot: AccessSyncSnapshot) throws {
        snapshots[snapshot.ownerUserID] = snapshot
        LocalStoreChanges.post(.access, ownerUserID: snapshot.ownerUserID)
    }

    func load(ownerUserID: UUID) throws -> AccessSyncSnapshot? {
        snapshots[ownerUserID]
    }
}
