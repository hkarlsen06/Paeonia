import Foundation

actor InMemoryPendingSyncOperationRepository: PendingSyncOperationPersisting {
    private var operations: [UUID: PendingSyncOperationSnapshot] = [:]

    func enqueue(_ request: PendingSyncOperationRequest) throws {
        defer { LocalStoreChanges.post(.pendingOperations, ownerUserID: request.ownerUserID) }
        try LocalPrivacyWriteGuard.shared.write(ownerUserID: request.ownerUserID, token: request.privacyToken) {
            operations[request.operation.id] = operations[request.operation.id] ?? PendingSyncOperationSnapshot(
                ownerUserID: request.ownerUserID,
                operation: request.operation,
                operationKind: request.operationKind,
                idempotencyScope: request.idempotencyScope,
                requestHash: request.requestHash,
                requestData: request.requestData,
                status: .queued,
                attemptCount: 0,
                lastAttemptAt: nil,
                nextRetryAt: nil,
                lastError: nil,
                completedAt: nil,
                waitedForSubscription: request.waitedForSubscription,
                coupleID: request.coupleID
            )
            for id in request.replacing { operations[id] = nil }
            for (id, data) in request.changing { operations[id]?.requestData = data }
        }
    }

    func readyOperations(
        ownerUserID: UUID,
        limit: Int,
        now: Date
    ) throws -> [PendingSyncOperationSnapshot] {
        let ready = operations.values
            .filter { operation in
                guard operation.ownerUserID == ownerUserID else {
                    return false
                }

                switch operation.status {
                case .queued, .retrying:
                    return true
                case .failedRetryable:
                    return operation.nextRetryAt.map { $0 <= now } ?? true
                case .unconfirmed, .refused, .sending, .failedTerminal, .succeeded:
                    return false
                }
            }
            .sorted {
                if $0.operation.localCreatedAt == $1.operation.localCreatedAt {
                    return $0.operation.clientSequence < $1.operation.clientSequence
                }

                return $0.operation.localCreatedAt < $1.operation.localCreatedAt
            }
        return Array(ready.prefix(limit))
    }

    func nextPendingOperationDate(ownerUserID: UUID, now: Date) throws -> Date? {
        operations.values
            .filter { $0.ownerUserID == ownerUserID }
            .compactMap { operation -> Date? in
                switch operation.status {
                case .retrying:
                    return now
                case .failedRetryable:
                    return operation.lastFailureKind == .uploading ? nil : operation.nextRetryAt ?? now
                case .queued, .unconfirmed, .refused, .sending, .failedTerminal, .succeeded:
                    return nil
                }
            }
            .min()
    }

    func inFlightOperations(
        ownerUserID: UUID,
        kind: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot] {
        let identity = PendingSyncAccess.currentIdentity
        return unfinished(ownerUserID: ownerUserID, kind: kind).filter {
            $0.status != .unconfirmed && $0.status != .refused && $0.isVisible(to: identity)
        }
    }

    func operationsForMediaRetention(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot]? {
        unfinished(ownerUserID: ownerUserID, kind: kind)
    }

    private func unfinished(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) -> [PendingSyncOperationSnapshot] {
        return operations.values
            .filter { $0.ownerUserID == ownerUserID && $0.operationKind == kind }
            .filter { operation in
                switch operation.status {
                case .queued, .sending, .retrying, .failedRetryable, .unconfirmed, .refused:
                    return true
                case .failedTerminal, .succeeded:
                    return false
                }
            }
            .sorted {
                if $0.operation.localCreatedAt == $1.operation.localCreatedAt {
                    return $0.operation.clientSequence < $1.operation.clientSequence
                }
                return $0.operation.localCreatedAt < $1.operation.localCreatedAt
            }
    }

    func current(_ operation: PendingSyncOperationSnapshot) throws -> PendingSyncOperationSnapshot? {
        operations[operation.operation.id].flatMap { $0.status.canStart ? $0 : nil }
    }

    func markSending(clientOperationID: UUID, at date: Date) throws {
        guard operations[clientOperationID]?.status.canStart == true
        else {
            throw PendingSyncOperationClaimError.notPending
        }
        update(id: clientOperationID, posts: false) { operation in
            snapshot(
                from: operation,
                progress: Progress(
                    status: .sending,
                    attemptCount: operation.attemptCount + 1,
                    lastAttemptAt: date,
                    nextRetryAt: operation.nextRetryAt,
                    lastError: nil,
                    completedAt: operation.completedAt
                )
            )
        }
    }

    func markSucceeded(clientOperationID: UUID, at date: Date) throws {
        update(id: clientOperationID) { operation in
            snapshot(
                from: operation,
                progress: Progress(
                    status: .succeeded,
                    attemptCount: operation.attemptCount,
                    lastAttemptAt: date,
                    nextRetryAt: nil,
                    lastError: nil,
                    completedAt: date
                )
            )
        }
    }

    func markRetryableFailure(
        clientOperationID: UUID,
        failure: PendingSyncFailure,
        nextRetryAt: Date?,
        at date: Date
    ) throws {
        update(id: clientOperationID) { operation in
            snapshot(
                from: operation,
                progress: Progress(
                    status: .failedRetryable,
                    attemptCount: failure.attemptCount(after: operation.status, current: operation.attemptCount),
                    lastAttemptAt: date,
                    nextRetryAt: nextRetryAt,
                    lastError: failure.lastError,
                    lastFailureKind: failure.kind,
                    completedAt: operation.completedAt,
                    timedOut: failure.timedOut,
                    subscriptionEnded: failure.subscriptionEnded
                )
            )
        }
    }

    func markTerminalFailure(
        clientOperationID: UUID,
        errorDescription: String,
        at date: Date
    ) throws {
        update(id: clientOperationID) { operation in
            snapshot(
                from: operation,
                progress: Progress(
                    status: .failedTerminal,
                    attemptCount: operation.attemptCount,
                    lastAttemptAt: date,
                    nextRetryAt: operation.nextRetryAt,
                    lastError: errorDescription,
                    completedAt: operation.completedAt
                )
            )
        }
    }

    // Async so this wins over the protocol extension default from an async caller.
    // swiftlint:disable:next async_without_await
    func discardUnsent(clientOperationID: UUID) async throws -> Bool {
        guard let operation = operations[clientOperationID] else { return false }
        guard operation.status != .sending, operation.status != .succeeded,
              operation.status != .unconfirmed, operation.attemptCount == 0,
              operation.lastFailureKind != .interrupted
        else { return false }
        operations[clientOperationID] = nil
        LocalStoreChanges.post(.pendingOperations, ownerUserID: operation.ownerUserID)
        return true
    }

    func deleteCompleted(ownerUserID: UUID) throws {
        let cutoff = Date().addingTimeInterval(-PendingSyncOperationRetention.terminal)
        operations = operations.filter { _, operation in
            guard operation.ownerUserID == ownerUserID else {
                return true
            }
            switch operation.status {
            case .succeeded:
                return false
            case .failedTerminal:
                return operation.operationKind != .updateLatestPartnerLocation
                    && (operation.lastAttemptAt ?? .distantPast) >= cutoff
            case .queued, .sending, .retrying, .failedRetryable, .unconfirmed, .refused:
                return true
            }
        }
    }

    func resetInFlight(ownerUserID: UUID) throws {
        for operation in operations.values
            where operation.ownerUserID == ownerUserID && operation.status == .sending {
            operations[operation.operation.id] = snapshot(
                from: operation,
                progress: Progress(
                    status: .retrying,
                    attemptCount: operation.attemptCount,
                    lastAttemptAt: operation.lastAttemptAt,
                    nextRetryAt: operation.nextRetryAt,
                    lastError: operation.lastError,
                    lastFailureKind: operation.lastFailureKind,
                    completedAt: operation.completedAt
                )
            )
        }
    }

    private func update(
        id: UUID,
        posts: Bool = true,
        transform: (PendingSyncOperationSnapshot) -> PendingSyncOperationSnapshot
    ) {
        guard let operation = operations[id], operation.status.canStart || operation.status == .sending else {
            return
        }

        operations[id] = transform(operation)
        if posts {
            LocalStoreChanges.post(.pendingOperations, ownerUserID: operation.ownerUserID)
        }
    }

}

extension InMemoryPendingSyncOperationRepository {
    // Match the async requirement, so a direct call never picks the protocol fallback.
    // swiftlint:disable:next async_without_await
    func markRefused(clientOperationID: UUID, errorDescription: String, at date: Date) async throws {
        update(id: clientOperationID) { operation in
            snapshot(from: operation, progress: Progress(
                status: .refused, attemptCount: operation.attemptCount, lastAttemptAt: date,
                nextRetryAt: nil, lastError: errorDescription, completedAt: nil
            ))
        }
    }

    func refusedOperations(
        ownerUserID: UUID, kind: SyncPendingOperationKind
    ) throws -> [PendingSyncOperationSnapshot] {
        let identity = PendingSyncAccess.currentIdentity
        return unfinished(ownerUserID: ownerUserID, kind: kind).filter {
            $0.status == .refused && $0.isVisible(to: identity)
        }
    }

    func requeue(_ clientOperationIDs: Set<UUID>) throws {
        for operation in clientOperationIDs.compactMap({ operations[$0] })
            where operation.status == .refused || operation.status.canStart {
            let isRefused = operation.status == .refused
            operations[operation.operation.id] = snapshot(from: operation, progress: Progress(
                status: .queued, attemptCount: isRefused ? 0 : operation.attemptCount,
                lastAttemptAt: operation.lastAttemptAt, nextRetryAt: nil,
                lastError: isRefused ? nil : operation.lastError, lastFailureKind: operation.lastFailureKind,
                completedAt: nil
            ))
            LocalStoreChanges.post(.pendingOperations, ownerUserID: operation.ownerUserID)
        }
    }

    func discard(_ clientOperationIDs: Set<UUID>) throws {
        for operation in clientOperationIDs.compactMap({ operations[$0] }) where operation.status != .sending {
            operations[operation.operation.id] = nil
            LocalStoreChanges.post(.pendingOperations, ownerUserID: operation.ownerUserID)
        }
    }

    func rewrite(_ requestData: [UUID: Data], discarding: Set<UUID>) throws {
        for (id, data) in requestData { operations[id]?.requestData = data }
        try discard(discarding)
    }

    func rewrite(_ clientOperationID: UUID, as kind: SyncPendingOperationKind, with requestData: Data) throws {
        update(id: clientOperationID) { operation in
            guard operation.status.canStart else { return operation }
            var changed = operation
            changed.operationKind = kind
            changed.requestData = requestData
            return changed
        }
    }

    func endRetryDelay(clientOperationID: UUID) throws {
        update(id: clientOperationID, posts: false) { operation in
            guard operation.canRetryEarly else { return operation }
            return snapshot(from: operation, progress: Progress(
                status: operation.status, attemptCount: operation.attemptCount, lastAttemptAt: operation.lastAttemptAt,
                nextRetryAt: nil, lastError: operation.lastError, lastFailureKind: operation.lastFailureKind,
                completedAt: operation.completedAt
            ))
        }
    }

    func markUnconfirmed(clientOperationID: UUID, at date: Date) throws {
        update(id: clientOperationID) { operation in
            guard operation.status == .sending else { return operation }
            return snapshot(from: operation, progress: Progress(
                status: .unconfirmed, attemptCount: operation.attemptCount, lastAttemptAt: date,
                nextRetryAt: nil, lastError: nil, completedAt: nil
            ))
        }
    }

    /// The fields a send changes. Everything else on the snapshot stays as it was.
    private struct Progress {
        let status: SyncPendingOperationStatus
        let attemptCount: Int
        let lastAttemptAt: Date?
        let nextRetryAt: Date?
        let lastError: String?
        var lastFailureKind: PendingSyncFailureKind?
        let completedAt: Date?
        var timedOut = false
        var subscriptionEnded = false
    }

    private func snapshot(
        from operation: PendingSyncOperationSnapshot,
        progress: Progress
    ) -> PendingSyncOperationSnapshot {
        let forget = operation.operationKind == .updateLatestPartnerLocation
            && (progress.status == .failedTerminal || progress.status == .succeeded)
        return PendingSyncOperationSnapshot(
            ownerUserID: operation.ownerUserID,
            operation: operation.operation,
            operationKind: operation.operationKind,
            idempotencyScope: operation.idempotencyScope,
            requestHash: forget ? nil : operation.requestHash,
            requestData: forget ? nil : operation.requestData,
            status: progress.status,
            attemptCount: progress.attemptCount,
            lastAttemptAt: progress.lastAttemptAt,
            nextRetryAt: progress.nextRetryAt,
            lastError: progress.lastError,
            lastFailureKind: progress.lastFailureKind,
            completedAt: progress.completedAt,
            timedOutAttempts: operation.timedOutAttempts + (progress.timedOut ? 1 : 0),
            waitedForSubscription: operation.waitedForSubscription || progress.subscriptionEnded,
            coupleID: operation.coupleID
        )
    }
}

extension InMemoryPendingSyncOperationRepository {
    // Match the async requirement so Swift selects this direct lookup over the protocol fallback.
    // swiftlint:disable:next async_without_await
    func isSending(_ operation: PendingSyncOperationSnapshot) async throws -> Bool {
        let current = operations[operation.operation.id]
        return current?.ownerUserID == operation.ownerUserID && current?.status == .sending
    }
}
