import Foundation
import SwiftData

extension MemoryRecordPersisting {
    /// Test and preview stores send the memory first and then its deletion.
    func removeUnsent(
        ownerUserID _: UUID, memoryID _: UUID, from _: any PendingSyncOperationPersisting, isKnownUnsent _: Bool
    ) throws -> [PendingSyncOperationSnapshot] { [] }
}

extension SwiftDataMemoryRecordRepository {
    // Match the async requirement, so a direct call never picks the protocol fallback.
    func removeUnsent(
        ownerUserID owner: UUID, memoryID: UUID, from queue: any PendingSyncOperationPersisting, isKnownUnsent: Bool
    ) async throws -> [PendingSyncOperationSnapshot] { // swiftlint:disable:this async_without_await
        guard let shared = queue as? SwiftDataPendingSyncOperationRepository, shared.container === container else {
            return []
        }
        let removed = try SwiftDataPendingSyncOperationRepository.exclusively {
            try Self.removeUnsent(
                memoryID, owner: owner, isKnownUnsent: isKnownUnsent, in: ModelContext(container)
            )
        }
        guard !removed.isEmpty else { return [] }
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: owner)
        MemoryRecordCache.shared.invalidate(container: container, ownerUserID: owner)
        LocalStoreChanges.post(.pendingOperations, ownerUserID: owner)
        LocalStoreChanges.post(.memories, ownerUserID: owner)
        return removed
    }

    private nonisolated static func removeUnsent(
        _ memoryID: UUID, owner: UUID, isKnownUnsent: Bool, in context: ModelContext
    ) throws -> [PendingSyncOperationSnapshot] {
        context.autosaveEnabled = false
        let writes = try unfinishedWrites(owner: owner, in: context).filter {
            $0.requestData.flatMap(MemoryPendingOperationRefresh.memoryID(in:)) == memoryID
        }
        guard writes.contains(where: { $0.operationKind == .hideMemory }),
              let create = writes.first(where: { $0.operationKind == .createMemory }),
              isKnownUnsent || create.isUntried,
              // The try that found out is still running.
              writes.allSatisfy({ $0.status != .sending || (isKnownUnsent && $0 === create) }),
              let memory = create.requestData.flatMap({
                  try? JSONDecoder().decode(CreateMemoryOperationPayload.self, from: $0)
              }),
              // A join that runs again would make this one again.
              memory.joinedFrom == nil else { return [] }
        // Both partners' phones pick the same ID for the memory of a call, so the server can have the partner's.
        // The deletion still has to go there, and the memory stays hidden here until it has.
        let isShared = memory.callID != nil
        let removed = writes.filter { !isShared || $0.operationKind != .hideMemory }
        let snapshots = removed.map(SwiftDataPendingSyncOperationRepository.snapshot(from:))
        removed.forEach(context.delete)
        if !isShared {
            try context.fetch(FetchDescriptor<LocalMemoryRecord>(predicate: #Predicate {
                $0.ownerUserID == owner && $0.memoryID == memoryID
            })).forEach(context.delete)
        }
        try context.save()
        return snapshots
    }
}

private extension LocalPendingSyncOperation {
    /// No try of it can have reached the server. `forgetTries` hides the tries of an old write, so an old one that
    /// anything has happened to counts as tried.
    nonisolated var isUntried: Bool {
        let write = SwiftDataPendingSyncOperationRepository.snapshot(from: self)
        return write.status.canStart && !write.hasBeenAttempted
            && (write.lastAttemptAt == nil || !write.operation.outsideReceiptWindow)
    }
}
