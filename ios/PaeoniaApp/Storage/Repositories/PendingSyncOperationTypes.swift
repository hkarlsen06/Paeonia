import Foundation

nonisolated struct PendingSyncOperationRequest: Equatable, Sendable {
    let ownerUserID: UUID
    let operation: SyncClientOperation
    let operationKind: SyncPendingOperationKind
    let idempotencyScope: String
    let requestHash: Data?
    let requestData: Data?
    let privacyToken: LocalPrivacyWriteGuard.Token?
    let coupleID: UUID?

    init(
        ownerUserID: UUID,
        operation: SyncClientOperation,
        operationKind: SyncPendingOperationKind,
        idempotencyScope: String,
        requestHash: Data? = nil,
        requestData: Data? = nil,
        privacyToken: LocalPrivacyWriteGuard.Token? = nil,
        coupleID: UUID? = nil
    ) {
        self.ownerUserID = ownerUserID
        self.operation = operation
        self.operationKind = operationKind
        self.idempotencyScope = idempotencyScope
        self.requestHash = requestHash
        self.requestData = requestData
        self.privacyToken = privacyToken ?? LocalPrivacyWriteGuard.shared.token(ownerUserID: ownerUserID)
        // Capture before hopping to the repository actor. Follow-up uploads
        // inherit the sender even if the app is already switching accounts.
        let identity = PendingSyncAccess.currentIdentity
        self.coupleID = coupleID ?? (identity?.userID == ownerUserID ? identity?.coupleID : nil)
    }
}

/// `markSending` throws this when the operation was cancelled or finished after
/// the drain read its batch.
nonisolated enum PendingSyncOperationClaimError: Error, Equatable, Sendable {
    case notPending
}

nonisolated struct PendingSyncOperationSnapshot: Equatable, Sendable {
    let ownerUserID: UUID
    let operation: SyncClientOperation
    let operationKind: SyncPendingOperationKind?
    let idempotencyScope: String
    let requestHash: Data?
    let requestData: Data?
    let status: SyncPendingOperationStatus
    let attemptCount: Int
    let lastAttemptAt: Date?
    let nextRetryAt: Date?
    /// For logs. Screens read `lastFailureKind`.
    let lastError: String?
    /// Set by a failed try that will be retried. Nil after a terminal failure.
    var lastFailureKind: PendingSyncFailureKind?
    let completedAt: Date?
    /// Tries that ran out of their time limit. The drain gives up after a few.
    var timedOutAttempts = 0
    var coupleID: UUID?
}

/// Why the last try of a queued write did not get through, as a screen needs it.
nonisolated enum PendingSyncFailureKind: String, Sendable {
    /// The phone has no connection (`PaeoniaFailure.offline`).
    case offline
    /// The write waits behind another one, or the server asked it to try later.
    case waiting
    /// The write never started because its original account or keys are unavailable.
    case awaitingAccess
    /// Access changed after a send started. The server may have accepted it,
    /// so taking it back still requires confirmation.
    case interrupted
    /// Anything that may happen on a working connection, such as a server error,
    /// a refusal or a timeout.
    case other

    var waitsForAccess: Bool { self == .awaitingAccess || self == .interrupted }
}

/// A failed try of a queued write that will be retried.
nonisolated struct PendingSyncFailure: Equatable, Sendable {
    let kind: PendingSyncFailureKind
    let description: String
    /// The try ran out of its time limit. The store counts these.
    var timedOut = false

    init(kind: PendingSyncFailureKind, description: String, timedOut: Bool = false) {
        self.kind = kind
        self.description = description
        self.timedOut = timedOut
    }

    init(_ error: any Error) {
        kind = PaeoniaFailure(error) == .offline ? .offline : .other
        description = error.logDescription
    }

    static let retryLater = PendingSyncFailure(kind: .waiting, description: "Retry later")

    static func awaitingAccess(afterSending: Bool) -> Self {
        Self(kind: afterSending ? .interrupted : .awaitingAccess, description: "Waiting for access")
    }

    func attemptCount(after status: SyncPendingOperationStatus, current: Int) -> Int {
        kind.waitsForAccess && status == .sending ? max(0, current - 1) : current
    }
}

extension PendingSyncOperationSnapshot {
    /// A try has ended without success. `lastError` covers the time after it,
    /// and the attempt count covers the next try, which clears `lastError`.
    ///
    /// Every write waits in the queue for a moment, also online. Show "Saved on
    /// this phone. We'll send it when you're online." only when this is true, so
    /// a normal send never flashes that line.
    nonisolated var hasFailedAttempt: Bool {
        lastError != nil || attemptCount > 1
    }

    /// The last try failed on what may be a working connection. A write that
    /// waits behind an earlier one and a phone with no connection do not count.
    nonisolated var failedWhileOnline: Bool {
        lastFailureKind == .other
    }
}
