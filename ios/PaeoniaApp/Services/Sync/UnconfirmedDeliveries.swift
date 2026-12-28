import Foundation
import SwiftData

nonisolated struct UnconfirmedDelivery: Equatable, Identifiable, Sendable {
    let id: UUID
    let kind: SyncPendingOperationKind?
    let createdAt: Date
    var writing: String?
}

/// A stopped write never becomes a send again. The review gets the person's
/// own eligible writing, never the full operation or its attachment paths.
@MainActor
struct UnconfirmedDeliveries {
    let list: @Sendable (EncryptionIdentity) async throws -> [UnconfirmedDelivery]
    let remove: @Sendable (EncryptionIdentity, UnconfirmedDelivery) async throws -> Void

    static let live = UnconfirmedDeliveries(
        list: { identity in try await UnconfirmedDeliveryStore.shared.list(identity) },
        remove: { identity, item in try await UnconfirmedDeliveryStore.shared.remove(item, for: identity) }
    )
}

actor UnconfirmedDeliveryStore {
    static let shared = UnconfirmedDeliveryStore(
        local: { PaeoniaLocalStore.sharedIfAvailable }, encryption: .shared
    )

    private let local: @Sendable () -> PaeoniaLocalStore?
    private let encryption: PaeoniaEncryption

    init(local: @escaping @Sendable () -> PaeoniaLocalStore?, encryption: PaeoniaEncryption) {
        self.local = local
        self.encryption = encryption
    }

    func list(_ identity: EncryptionIdentity) throws -> [UnconfirmedDelivery] {
        try validate(identity)
        guard let local = local() else { throw ContentProtectionError.locked }
        let owner = identity.userID
        let stopped = SyncPendingOperationStatus.unconfirmed.rawValue
        let descriptor = FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate { operation in
                operation.ownerUserID == owner && operation.statusRawValue == stopped
            },
            sortBy: [SortDescriptor(\.localCreatedAt), SortDescriptor(\.clientSequence)]
        )
        let items = try ModelContext(local.container).fetch(descriptor).map { item($0, for: identity) }
        try validate(identity)
        return items
    }

    func remove(_ delivery: UnconfirmedDelivery, for identity: EncryptionIdentity) throws {
        let owner = identity.userID
        let token = LocalPrivacyWriteGuard.shared.token(ownerUserID: owner)
        try validate(identity)
        guard let local = local() else { throw ContentProtectionError.locked }
        let id = delivery.id
        let context = ModelContext(local.container)
        let descriptor = FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate { operation in
                operation.ownerUserID == owner && operation.clientOperationID == id
            }
        )
        guard let operation = try context.fetch(descriptor).first,
              operation.status == .unconfirmed, item(operation, for: identity) == delivery else {
            throw ContentProtectionError.staleRevision
        }
        try LocalPrivacyWriteGuard.shared.write(ownerUserID: owner, token: token) {
            try validate(identity)
            try encryption.forgetStopped([id], for: identity)
            context.delete(operation)
            try context.save()
            PendingSyncOperationCache.shared.invalidate(container: local.container, ownerUserID: owner)
        }
        LocalStoreChanges.post(.pendingOperations, ownerUserID: owner)
    }

    private func item(_ operation: LocalPendingSyncOperation, for identity: EncryptionIdentity) -> UnconfirmedDelivery {
        let change = SwiftDataPendingSyncOperationRepository.snapshot(from: operation)
        return .init(
            id: operation.clientOperationID, kind: operation.operationKind, createdAt: operation.localCreatedAt,
            writing: UnconfirmedDeliveryText.read(change, for: identity)
        )
    }

    private func validate(_ identity: EncryptionIdentity) throws {
        try Task.checkCancellation()
        guard try encryption.requireIdentity() == identity else { throw ContentProtectionError.revoked }
    }
}
