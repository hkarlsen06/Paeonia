import Foundation
import SwiftData
import Synchronization

protocol PendingSyncOperationPersisting: Actor {
    func enqueue(_ request: PendingSyncOperationRequest) async throws
    /// Queues all of them in one save, or none, such as one picture sent to several places.
    func enqueue(_ requests: [PendingSyncOperationRequest]) async throws

    func readyOperations(
        ownerUserID: UUID,
        limit: Int,
        now: Date
    ) async throws -> [PendingSyncOperationSnapshot]
    func nextPendingOperationDate(ownerUserID: UUID, now: Date) async throws -> Date?
    /// The same, without the retry dates of writes that something else than the clock starts.
    func nextPendingOperationDate(ownerUserID: UUID, now: Date, besides waiting: Set<UUID>) async throws -> Date?

    /// Operations of a kind that haven't finished yet — queued, sending, retrying, or
    /// waiting to retry. Used to show a "still sending" state that survives relaunch.
    func inFlightOperations(
        ownerUserID: UUID,
        kind: SyncPendingOperationKind
    ) async throws -> [PendingSyncOperationSnapshot]

    /// Cleanup must keep the files of every unfinished write for this owner, including
    /// those hidden from the current relationship. Nil means cleanup must wait.
    func operationsForMediaRetention(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) async throws -> [PendingSyncOperationSnapshot]?

    /// The write as it is now, or nil when it is gone, over or already sending. A run reads many writes at once, and
    /// one of them can change those behind it.
    func current(_ operation: PendingSyncOperationSnapshot) async throws -> PendingSyncOperationSnapshot?
    func markSending(clientOperationID: UUID, at date: Date) async throws
    func isSending(_ operation: PendingSyncOperationSnapshot) async throws -> Bool
    func markSucceeded(clientOperationID: UUID, at date: Date) async throws
    func markUnconfirmed(clientOperationID: UUID, at date: Date) throws
    func markRetryableFailure(
        clientOperationID: UUID,
        failure: PendingSyncFailure,
        nextRetryAt: Date?,
        at date: Date
    ) async throws
    func markTerminalFailure(
        clientOperationID: UUID,
        errorDescription: String,
        at date: Date
    ) async throws
    /// Keeps a write the server will never take as it is, for the person to decide about.
    func markRefused(clientOperationID: UUID, errorDescription: String, at date: Date) async throws
    /// The refused writes of a kind, oldest first.
    func refusedOperations(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) async throws -> [PendingSyncOperationSnapshot]
    /// Puts refused writes back in line as they are, under the same operation IDs, and ends the retry
    /// delay of failed ones. A write that is sending or finished stays as it is.
    func requeue(_ clientOperationIDs: Set<UUID>) async throws
    /// Deletes writes the person no longer wants sent. One that is sending now stays.
    func discard(_ clientOperationIDs: Set<UUID>) async throws
    /// Gives queued writes new request data and discards others, in one save.
    func rewrite(_ requestData: [UUID: Data], discarding: Set<UUID>) async throws
    /// Turns a waiting write into one of another kind that says the same, under its own operation ID. One that is
    /// sending or over stays as it is.
    func rewrite(
        _ clientOperationID: UUID, as kind: SyncPendingOperationKind, with requestData: Data
    ) async throws
    /// Ends the delay before the next try of a write that `canRetryEarly`. Any other write stays as it is.
    func endRetryDelay(clientOperationID: UUID) async throws
    /// The writes of a kind that gave up, oldest first, until `deleteCompleted` deletes them.
    func givenUpOperations(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) async throws -> [PendingSyncOperationSnapshot]
    /// Gives a write new request data, and puts it back in line if it gave up or was refused, in one save.
    func revive(_ clientOperationID: UUID, with requestData: Data) async throws
    func deleteCompleted(ownerUserID: UUID) async throws
    func resetInFlight(ownerUserID: UUID) async throws

    /// Removes a write the user took back before it was ever tried, with everything it
    /// carries (a message's photos and recording). Returns false and keeps the write when
    /// it is missing, sending now, finished, or was tried before, since the server may already have it
    /// when the answer got lost.
    func discardUnsent(clientOperationID: UUID) async throws -> Bool
}

extension PendingSyncOperationPersisting {
    /// Test and preview stores that no "Try again" reaches keep every delay.
    func endRetryDelay(clientOperationID _: UUID) throws {}

    /// Test and preview stores where nothing waits.
    func nextPendingOperationDate(ownerUserID: UUID, now: Date, besides _: Set<UUID>) async throws -> Date? {
        try await nextPendingOperationDate(ownerUserID: ownerUserID, now: now)
    }

    /// Test and preview stores have no save that takes them together.
    func enqueue(_ requests: [PendingSyncOperationRequest]) async throws {
        for request in requests { try await enqueue(request) }
    }

    /// Test and preview stores that cannot preserve a stopped delivery
    /// must refuse the transition without claiming to have saved a copy.
    func markUnconfirmed(clientOperationID: UUID, at date: Date) throws {
        throw PendingSyncOperationClaimError.notPending
    }

    /// A store with only a presentation query cannot safely identify unused files.
    func operationsForMediaRetention(
        ownerUserID _: UUID, kind _: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot]? { nil }

    /// Test and preview stores where no write changes another one.
    func current(_ operation: PendingSyncOperationSnapshot) throws -> PendingSyncOperationSnapshot? { operation }

    func isSending(_ operation: PendingSyncOperationSnapshot) async throws -> Bool {
        guard let kind = operation.operationKind else { return false }
        return try await inFlightOperations(ownerUserID: operation.ownerUserID, kind: kind).contains {
            $0.operation.id == operation.operation.id && $0.status == .sending
        }
    }

    /// Stores that keep no payload of their own only mark the write as given up. The drain
    /// refuses to start a write that gave up.
    func discardUnsent(clientOperationID: UUID) async throws -> Bool {
        try await markTerminalFailure(
            clientOperationID: clientOperationID,
            errorDescription: "The user took the write back before it was sent",
            at: Date()
        )
        return true
    }
}

nonisolated enum PendingSyncOperationRetention {
    /// How long a write that gave up stays on the phone before it is deleted.
    static let terminal: TimeInterval = 7 * 24 * 60 * 60
}

actor SwiftDataPendingSyncOperationRepository: PendingSyncOperationPersisting {
    nonisolated let container: ModelContainer

    /// Every service has a queue of its own over the same store. A send that starts and the person taking the
    /// write back both hold this, so only one of them happens.
    private static let starts = Mutex(())

    static func exclusively<Value>(_ body: () throws -> Value) rethrows -> Value {
        try starts.withLock { _ in try body() }
    }

    init(container: ModelContainer) {
        self.container = container
    }

    func enqueue(_ request: PendingSyncOperationRequest) throws {
        try enqueue([request])
    }

    func enqueue(_ requests: [PendingSyncOperationRequest]) throws {
        let context = ModelContext(container)
        try Self.save(requests, in: context)
    }

    /// Saves `requests` with everything else that `context` has not saved yet, or none of it.
    nonisolated static func save(_ requests: [PendingSyncOperationRequest], in context: ModelContext) throws {
        try admitted(requests[...]) {
            for request in requests where try fetchOperation(id: request.operation.id, in: context) == nil {
                let operation = LocalPendingSyncOperation(
                    ownerUserID: request.ownerUserID,
                    operation: request.operation,
                    operationKind: request.operationKind,
                    idempotencyScope: try storedScope(of: request, in: context),
                    requestHash: request.requestHash,
                    requestData: request.requestData
                )
                operation.waitedForSubscription = request.waitedForSubscription
                context.insert(operation)
            }
            for request in requests {
                for id in request.replacing {
                    if let replaced = try fetchOperation(id: id, in: context) { context.delete(replaced) }
                }
                for (id, data) in request.changing {
                    try fetchOperation(id: id, in: context)?.requestData = data
                }
            }
            try context.save()
        }
        for owner in Set(requests.map(\.ownerUserID)) {
            PendingSyncOperationCache.shared.invalidate(container: context.container, ownerUserID: owner)
            LocalStoreChanges.post(.pendingOperations, ownerUserID: owner)
        }
    }

    /// Runs `body` while every request's token holds, so a purge waits for it or refuses all of it.
    private nonisolated static func admitted(
        _ requests: ArraySlice<PendingSyncOperationRequest>, _ body: () throws -> Void
    ) throws {
        guard let request = requests.first else { return try body() }
        try LocalPrivacyWriteGuard.shared.write(ownerUserID: request.ownerUserID, token: request.privacyToken) {
            try admitted(requests.dropFirst(), body)
        }
    }

    private nonisolated static func storedScope(
        of request: PendingSyncOperationRequest, in context: ModelContext
    ) throws -> String {
        let owner = request.ownerUserID
        var couple = request.coupleID
        if couple == nil, request.operationKind != .setFirstDayStartedOn {
            // A locked phone can still queue work for the relationship it was
            // showing. Only this initial insert may consult the cached snapshot.
            var descriptor = FetchDescriptor<LocalAccessSyncSnapshot>(
                predicate: #Predicate { $0.ownerUserID == owner }
            )
            descriptor.fetchLimit = 1
            if let data = try context.fetch(descriptor).first?.relationshipStateData {
                couple = try? JSONDecoder().decode(RemoteRelationshipState.self, from: data).coupleID
            }
        }
        return PendingSyncScope(name: request.idempotencyScope, coupleID: couple).stored
    }

    func readyOperations(
        ownerUserID: UUID,
        limit: Int,
        now: Date
    ) throws -> [PendingSyncOperationSnapshot] {
        let context = ModelContext(container)
        let queued = SyncPendingOperationStatus.queued.rawValue
        let retrying = SyncPendingOperationStatus.retrying.rawValue
        let failedRetryable = SyncPendingOperationStatus.failedRetryable.rawValue
        let descriptor = FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate { operation in
                operation.ownerUserID == ownerUserID
                    && (operation.statusRawValue == queued
                        || operation.statusRawValue == retrying
                        || operation.statusRawValue == failedRetryable)
            },
            sortBy: [
                SortDescriptor(\.localCreatedAt),
                SortDescriptor(\.clientSequence)
            ]
        )

        // Only the retry date is left to check here, on the few rows that failed.
        let operations = try context.fetch(descriptor)
            .filter { operation in
                operation.status != .failedRetryable || operation.nextRetryAt.map { $0 <= now } ?? true
            }
            .prefix(limit)

        return operations.map(Self.snapshot(from:))
    }

    func nextPendingOperationDate(ownerUserID: UUID, now: Date) throws -> Date? {
        try nextPendingOperationDate(ownerUserID: ownerUserID, now: now, besides: [])
    }

    func nextPendingOperationDate(ownerUserID: UUID, now: Date, besides waiting: Set<UUID>) throws -> Date? {
        let context = ModelContext(container)
        let retrying = SyncPendingOperationStatus.retrying.rawValue
        let failedRetryable = SyncPendingOperationStatus.failedRetryable.rawValue
        let descriptor = FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate { operation in
                operation.ownerUserID == ownerUserID
                    && (operation.statusRawValue == retrying || operation.statusRawValue == failedRetryable)
            }
        )

        // The end of its upload starts the run for an uploading write, not the clock.
        return try context.fetch(descriptor)
            .filter { operation in
                !waiting.contains(operation.clientOperationID)
                    && (operation.status == .retrying || operation.lastFailureKind != .uploading)
            }
            .map { operation in
                operation.status == .retrying ? now : operation.nextRetryAt ?? now
            }
            .min()
    }

    func current(_ operation: PendingSyncOperationSnapshot) throws -> PendingSyncOperationSnapshot? {
        let row = try Self.fetchOperation(id: operation.operation.id, in: ModelContext(container))
        return row.flatMap { $0.status.canStart ? Self.snapshot(from: $0) : nil }
    }

    func markSending(clientOperationID: UUID, at date: Date) throws {
        let ownerUserID = try Self.exclusively {
            let context = ModelContext(container)
            // The batch was read earlier. An operation cancelled, finished, or purged
            // since then must not be sent.
            guard let operation = try Self.fetchOperation(id: clientOperationID, in: context),
                  operation.status.canStart
            else {
                throw PendingSyncOperationClaimError.notPending
            }
            operation.markSending(at: date)
            // No post. A write that starts sending is still waiting, so no screen changes.
            try context.save()
            return operation.ownerUserID
        }
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: ownerUserID)
    }

    func markSucceeded(clientOperationID: UUID, at date: Date) throws {
        try update(clientOperationID: clientOperationID) { operation in
            operation.markSucceeded(at: date)
        }
    }

    func markRetryableFailure(
        clientOperationID: UUID,
        failure: PendingSyncFailure,
        nextRetryAt: Date?,
        at date: Date
    ) throws {
        try update(clientOperationID: clientOperationID) { operation in
            operation.attemptCount = failure.attemptCount(after: operation.status, current: operation.attemptCount)
            operation.markRetryableFailure(
                failure,
                nextRetryAt: nextRetryAt,
                at: date
            )
        }
    }

    func endRetryDelay(clientOperationID: UUID) throws {
        let context = ModelContext(container)
        guard let operation = try Self.fetchOperation(id: clientOperationID, in: context),
              Self.snapshot(from: operation).canRetryEarly else { return }
        let ownerUserID = operation.ownerUserID
        operation.nextRetryAt = nil
        // No post. The write still waits, so no screen changes.
        try context.save()
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: ownerUserID)
    }

    func markTerminalFailure(
        clientOperationID: UUID,
        errorDescription: String,
        at date: Date
    ) throws {
        try update(clientOperationID: clientOperationID) { operation in
            operation.markTerminalFailure(errorDescription, at: date)
        }
    }

    /// Deletes the writes the server accepted, and the ones that gave up more than
    /// `terminalRetention` ago. No screen reads either kind, and neither changes
    /// what a screen shows, so this posts nothing.
    func deleteCompleted(ownerUserID: UUID) throws {
        let context = ModelContext(container)
        let succeeded = SyncPendingOperationStatus.succeeded.rawValue
        let failedTerminal = SyncPendingOperationStatus.failedTerminal.rawValue
        let descriptor = FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate { operation in
                operation.ownerUserID == ownerUserID
                    && (operation.statusRawValue == succeeded || operation.statusRawValue == failedTerminal)
            }
        )

        let cutoff = Date().addingTimeInterval(-PendingSyncOperationRetention.terminal)
        let deletable = try context.fetch(descriptor).filter { operation in
            // Older builds kept a failed fix for a week. Clear those rows on the first drain after upgrade.
            operation.status == .succeeded || operation.operationKind == .updateLatestPartnerLocation
                || (operation.lastAttemptAt ?? .distantPast) < cutoff
        }
        guard !deletable.isEmpty else {
            return
        }
        deletable.forEach(context.delete)
        try context.save()
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: ownerUserID)
    }

    // Async so this wins over the protocol extension default from an async caller.
    // swiftlint:disable:next async_without_await
    func discardUnsent(clientOperationID: UUID) async throws -> Bool {
        let owner: UUID? = try Self.exclusively {
            let context = ModelContext(container)
            guard let operation = try Self.fetchOperation(id: clientOperationID, in: context),
                  operation.status != .sending, operation.status != .succeeded,
                  operation.status != .unconfirmed, operation.attemptCount == 0,
                  operation.lastFailureKind != .interrupted
            else { return nil }
            let ownerUserID = operation.ownerUserID
            context.delete(operation)
            try context.save()
            return ownerUserID
        }
        guard let ownerUserID = owner else { return false }
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: ownerUserID)
        LocalStoreChanges.post(.pendingOperations, ownerUserID: ownerUserID)
        return true
    }

    /// A write that was sending when the app stopped goes back to waiting. Its
    /// state is still "not sent yet" for every screen, so this posts nothing.
    func resetInFlight(ownerUserID: UUID) throws {
        let context = ModelContext(container)
        let sending = SyncPendingOperationStatus.sending.rawValue
        let location = SyncPendingOperationKind.updateLatestPartnerLocation.rawValue
        let descriptor = FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate { operation in
                operation.ownerUserID == ownerUserID
                    && (operation.statusRawValue == sending || operation.operationKindRawValue == location)
            }
        )
        for operation in try context.fetch(descriptor) {
            if operation.status == .sending { operation.status = .retrying }
            if operation.operationKind == .updateLatestPartnerLocation {
                try operation.removeLegacyCoordinates()
            }
        }
        guard context.hasChanges else { return }
        try context.save()
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: ownerUserID)
    }

    func update(
        clientOperationID: UUID,
        mutate: (LocalPendingSyncOperation) -> Void
    ) throws {
        let owner: UUID? = try Self.exclusively {
            let context = ModelContext(container)
            // A late response must never revive a cancelled or superseded operation.
            guard let operation = try Self.fetchOperation(id: clientOperationID, in: context),
                  operation.status.canStart || operation.status == .sending else { return nil }
            mutate(operation)
            try context.save()
            return operation.ownerUserID
        }
        guard let owner else { return }
        PendingSyncOperationCache.shared.invalidate(container: container, ownerUserID: owner)
        LocalStoreChanges.post(.pendingOperations, ownerUserID: owner)
    }

    nonisolated static func fetchOperation(
        id: UUID,
        in context: ModelContext
    ) throws -> LocalPendingSyncOperation? {
        var descriptor = FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate { operation in
                operation.clientOperationID == id
            }
        )
        descriptor.fetchLimit = 1
        return try context.fetch(descriptor).first
    }

    static func snapshot(
        from operation: LocalPendingSyncOperation
    ) -> PendingSyncOperationSnapshot {
        let scope = PendingSyncScope(stored: operation.idempotencyScope)
        return PendingSyncOperationSnapshot(
            ownerUserID: operation.ownerUserID,
            operation: operation.operationEnvelope,
            operationKind: operation.operationKind,
            idempotencyScope: scope.name,
            requestHash: operation.requestHash,
            requestData: operation.requestData,
            status: operation.status,
            attemptCount: operation.attemptCount,
            lastAttemptAt: operation.lastAttemptAt,
            nextRetryAt: operation.nextRetryAt,
            lastError: operation.lastError,
            lastFailureKind: operation.lastFailureKind,
            completedAt: operation.completedAt,
            timedOutAttempts: operation.timedOutAttempts,
            waitedForSubscription: operation.waitedForSubscription,
            coupleID: scope.coupleID
        )
    }
}

extension SwiftDataPendingSyncOperationRepository {
    func markUnconfirmed(clientOperationID: UUID, at date: Date) throws {
        try update(clientOperationID: clientOperationID) { operation in
            guard operation.status == .sending else { return }
            operation.status = .unconfirmed
            operation.lastAttemptAt = date
            operation.nextRetryAt = nil
            operation.lastFailureKindRawValue = nil
            operation.lastError = nil
        }
    }

    func inFlightOperations(
        ownerUserID: UUID,
        kind: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot] {
        let identity = PendingSyncAccess.currentIdentity
        return try unfinished(ownerUserID: ownerUserID, kind: kind).filter {
            $0.status != .unconfirmed && $0.status != .refused && $0.isVisible(to: identity)
        }
    }

    func operationsForMediaRetention(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot]? {
        try unfinished(ownerUserID: ownerUserID, kind: kind)
    }

    func unfinished(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot] {
        if let cached = PendingSyncOperationCache.unfinished(
            for: container, ownerUserID: ownerUserID, kind: kind
        ) {
            return cached
        }
        let writes = PendingSyncOperationCache.shared.writes
        let context = ModelContext(container)
        let queued = SyncPendingOperationStatus.queued.rawValue
        let sending = SyncPendingOperationStatus.sending.rawValue
        let retrying = SyncPendingOperationStatus.retrying.rawValue
        let failedRetryable = SyncPendingOperationStatus.failedRetryable.rawValue
        let unconfirmed = SyncPendingOperationStatus.unconfirmed.rawValue
        let refused = SyncPendingOperationStatus.refused.rawValue
        let descriptor = FetchDescriptor<LocalPendingSyncOperation>(
            predicate: #Predicate { operation in
                operation.ownerUserID == ownerUserID
                    && (operation.statusRawValue == queued
                        || operation.statusRawValue == sending
                        || operation.statusRawValue == unconfirmed
                        || operation.statusRawValue == refused
                        || operation.statusRawValue == retrying
                        || operation.statusRawValue == failedRetryable)
            },
            sortBy: [
                SortDescriptor(\.localCreatedAt),
                SortDescriptor(\.clientSequence)
            ]
        )

        let all = try context.fetch(descriptor).map(Self.snapshot(from:))
        PendingSyncOperationCache.store(all, for: container, ownerUserID: ownerUserID, readAt: writes)
        return all.filter { $0.operationKind == kind }
    }

    // Recheck after suspending without loading any pending attachment bytes.
    // Match the async requirement so Swift selects this direct lookup over the protocol fallback.
    // swiftlint:disable:next async_without_await
    func isSending(_ operation: PendingSyncOperationSnapshot) async throws -> Bool {
        let context = ModelContext(container)
        let current = try Self.fetchOperation(id: operation.operation.id, in: context)
        return current?.ownerUserID == operation.ownerUserID && current?.status == .sending
    }
}
