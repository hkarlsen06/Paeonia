import Foundation
import SwiftData

nonisolated extension SyncPendingOperationKind {
    /// The writes that take away a chat message, a memory, or a photo or note in one.
    static let deletions: Set<Self> = [.deleteThreadMessage, .hideMemory, .removeMemoryMedia, .deleteMemoryNote]
}

extension SwiftDataPendingSyncOperationRepository {
    /// Puts the deletions that builds up to 1.1 stopped after 29 days back in line, as tried ones
    /// (`mustConfirmDelivery`). Returns false when there were none. The caller clears the queue's cache after it saves.
    nonisolated static func resumeDeletions(owner: UUID, in context: ModelContext) throws -> Bool {
        let stopped = SyncPendingOperationStatus.unconfirmed.rawValue
        let deletions = try context.fetch(FetchDescriptor<LocalPendingSyncOperation>(predicate: #Predicate {
            $0.ownerUserID == owner && $0.statusRawValue == stopped
        })).filter { $0.operationKind.map(SyncPendingOperationKind.deletions.contains) == true }
        for deletion in deletions {
            deletion.status = .retrying
            deletion.nextRetryAt = nil
        }
        return !deletions.isEmpty
    }
}
