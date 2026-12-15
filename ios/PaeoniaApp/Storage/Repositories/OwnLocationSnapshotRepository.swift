import Foundation
import SwiftData

nonisolated enum LocationUploadResult: Sendable {
    case accepted(OwnLocationSnapshot?)
    case rejected
}

protocol OwnLocationSnapshotPersisting: Actor {
    func save(_ snapshot: OwnLocationSnapshot) async throws
    func saveIfNewer(_ snapshot: OwnLocationSnapshot) async throws
    func load(ownerUserID: UUID, coupleID: UUID) async throws -> OwnLocationSnapshot?
    func finishUpload(
        ownerUserID: UUID, coupleID: UUID, operationID: UUID, result: LocationUploadResult
    ) async throws
    func delete(ownerUserID: UUID, coupleID: UUID) async throws
}

nonisolated extension OwnLocationSnapshot {
    /// A pause, opt-out or newer update can take the place of the request while it is in flight.
    func finishing(_ operationID: UUID, with result: LocationUploadResult) -> OwnLocationSnapshot? {
        guard operationID == pendingOperationID else { return self }
        guard case let .accepted(confirmed) = result else { return nil }
        if let confirmed, confirmed.location.capturedAt >= location.capturedAt { return confirmed }
        return OwnLocationSnapshot(
            ownerUserID: ownerUserID, coupleID: coupleID, location: location, source: source,
            pendingOperationID: nil, updatedAt: Date()
        )
    }
}

actor SwiftDataOwnLocationSnapshotRepository: OwnLocationSnapshotPersisting {
    /// The background uploader, map and sync outbox use separate actors on the same container.
    private static let writeLock = NSLock()
    private let container: ModelContainer

    init(container: ModelContainer) {
        self.container = container
    }

    func save(_ snapshot: OwnLocationSnapshot) throws {
        try write(ownerUserID: snapshot.ownerUserID, coupleID: snapshot.coupleID) { _ in snapshot }
    }

    func saveIfNewer(_ snapshot: OwnLocationSnapshot) throws {
        try write(ownerUserID: snapshot.ownerUserID, coupleID: snapshot.coupleID) { current in
            if let current, current.location.capturedAt >= snapshot.location.capturedAt { return current }
            return snapshot
        }
    }

    func load(ownerUserID: UUID, coupleID: UUID) throws -> OwnLocationSnapshot? {
        try fetch(ownerUserID: ownerUserID, coupleID: coupleID, in: ModelContext(container))?.snapshot
    }

    func finishUpload(
        ownerUserID: UUID, coupleID: UUID, operationID: UUID, result: LocationUploadResult
    ) throws {
        try write(ownerUserID: ownerUserID, coupleID: coupleID) { $0?.finishing(operationID, with: result) }
    }

    func delete(ownerUserID: UUID, coupleID: UUID) throws {
        try write(ownerUserID: ownerUserID, coupleID: coupleID) { _ in nil }
    }

    private func write(
        ownerUserID: UUID,
        coupleID: UUID,
        next: (OwnLocationSnapshot?) -> OwnLocationSnapshot?
    ) throws {
        let changed = try Self.writeLock.withLock {
            let context = ModelContext(container)
            let row = try fetch(ownerUserID: ownerUserID, coupleID: coupleID, in: context)
            let previous = row?.snapshot
            let value = next(previous)
            guard previous != value else { return false }
            if let value {
                if let row {
                    row.update(from: value)
                } else {
                    context.insert(LocalOwnLocationSnapshot(snapshot: value))
                }
            } else if let row {
                context.delete(row)
            }
            try context.save()
            return true
        }
        if changed { LocalStoreChanges.post(.ownLocation, ownerUserID: ownerUserID) }
    }

    private func fetch(
        ownerUserID: UUID,
        coupleID: UUID,
        in context: ModelContext
    ) throws -> LocalOwnLocationSnapshot? {
        let storageKey = LocalOwnLocationSnapshot.storageKey(ownerUserID: ownerUserID, coupleID: coupleID)
        var descriptor = FetchDescriptor<LocalOwnLocationSnapshot>(
            predicate: #Predicate { snapshot in
                snapshot.storageKey == storageKey
            }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }
}
