import Foundation
import SwiftData

extension PendingSyncOperationPersisting {
    /// Test and preview stores that show no refused write end it.
    func markRefused(clientOperationID: UUID, errorDescription: String, at date: Date) async throws {
        try await markTerminalFailure(
            clientOperationID: clientOperationID, errorDescription: errorDescription, at: date
        )
    }

    func refusedOperations(
        ownerUserID _: UUID, kind _: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot] { [] }

    func requeue(_: Set<UUID>) throws {}

    func discard(_: Set<UUID>) throws {}

    func rewrite(_: [UUID: Data], discarding _: Set<UUID>) throws {}

    func rewrite(_: UUID, as _: SyncPendingOperationKind, with _: Data) throws {}

    func givenUpOperations(
        ownerUserID _: UUID, kind _: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot] { [] }

    func revive(_: UUID, with _: Data) throws {}
}

extension SwiftDataPendingSyncOperationRepository {
    // Match the async requirement, so a direct call never picks the protocol fallback.
    // swiftlint:disable:next async_without_await
    func markRefused(clientOperationID: UUID, errorDescription: String, at date: Date) async throws {
        try update(clientOperationID: clientOperationID) { operation in
            operation.markRefused(errorDescription, at: date)
        }
    }

    func refusedOperations(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot] {
        let identity = PendingSyncAccess.currentIdentity
        return try unfinished(ownerUserID: ownerUserID, kind: kind).filter {
            $0.status == .refused && $0.isVisible(to: identity)
        }
    }

    func requeue(_ clientOperationIDs: Set<UUID>) throws {
        try change(clientOperationIDs) { operation, _ in
            guard operation.status == .refused || operation.status.canStart else { return }
            operation.requeue()
        }
    }

    func discard(_ clientOperationIDs: Set<UUID>) throws {
        try change(clientOperationIDs) { operation, context in
            guard operation.status != .sending else { return }
            context.delete(operation)
        }
    }

    func rewrite(_ requestData: [UUID: Data], discarding: Set<UUID>) throws {
        try change(discarding.union(requestData.keys)) { operation, context in
            let id = operation.clientOperationID
            if let data = requestData[id] {
                operation.requestData = data
            } else if operation.status != .sending {
                context.delete(operation)
            }
        }
    }

    func rewrite(_ clientOperationID: UUID, as kind: SyncPendingOperationKind, with requestData: Data) throws {
        try change([clientOperationID]) { operation, _ in
            guard operation.status.canStart else { return }
            operation.operationKind = kind
            operation.requestData = requestData
        }
    }

    func givenUpOperations(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot] {
        let (gaveUp, kind) = (SyncPendingOperationStatus.failedTerminal.rawValue, kind.rawValue)
        return try ModelContext(container).fetch(FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate {
                $0.ownerUserID == ownerUserID && $0.operationKindRawValue == kind && $0.statusRawValue == gaveUp
            },
            sortBy: [SortDescriptor(\.localCreatedAt), SortDescriptor(\.clientSequence)]
        )).map(Self.snapshot(from:))
    }

    func revive(_ clientOperationID: UUID, with requestData: Data) throws {
        try change([clientOperationID]) { operation, _ in
            operation.requestData = requestData
            if operation.status == .failedTerminal || operation.status == .refused { operation.requeue() }
        }
    }

    /// Changes all of `ids` in one save, or none of them.
    private func change(_ ids: Set<UUID>, _ body: (LocalPendingSyncOperation, ModelContext) -> Void) throws {
        let context = ModelContext(container)
        let operations = try ids.compactMap { try Self.fetchOperation(id: $0, in: context) }
        let owners = Set(operations.map(\.ownerUserID))
        for operation in operations { body(operation, context) }
        guard context.hasChanges else { return }
        try context.save()
        for owner in owners {
            PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: owner)
            LocalStoreChanges.post(.pendingOperations, ownerUserID: owner)
        }
    }
}
