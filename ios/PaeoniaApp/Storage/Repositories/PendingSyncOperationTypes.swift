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
    /// Writes this one is sent in place of. They leave the queue in the same save.
    var replacing: Set<UUID> = []
    /// Queued writes this one changes, with their new request data. They change in the same save.
    var changing: [UUID: Data] = [:]
    /// It waited through a lapse before it came to the queue, in the share menu's folder (`hasMissedItsDay`).
    var waitedForSubscription = false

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
    var operationKind: SyncPendingOperationKind?
    let idempotencyScope: String
    let requestHash: Data?
    var requestData: Data?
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
    /// The couple had no subscription for a while as this waited here.
    var waitedForSubscription = false
    var coupleID: UUID?
}

/// Why the last try of a queued write did not get through, as a screen needs it.
nonisolated enum PendingSyncFailureKind: String, Sendable {
    /// The phone has no connection (`PaeoniaFailure.offline`).
    case offline
    /// The write waits behind another one, or for a read of what the server made of it.
    case waiting
    /// The server asked for a wait, because this person sent too much at once.
    case tooManyRequests
    /// The write never started because its original account or keys are unavailable.
    case awaitingAccess
    /// Access changed after a send started. The server may have accepted it,
    /// so taking it back still requires confirmation.
    case interrupted
    /// iOS is sending the write's files. Nothing has failed, and it goes on when they have arrived.
    case uploading
    /// The server or a time limit ended an upload that was still sending (`UploadCutShort`).
    case cutShort
    /// The server can't be reached or answers too late, which says nothing about the write. The phone may still
    /// have a connection, so screens don't blame it.
    case noAnswer
    /// Anything that may happen on a working connection, such as a server error or a refusal.
    case other

    var waitsForAccess: Bool { self == .awaitingAccess || self == .interrupted }

    /// Whether "Try again" may send the write before its delay ends.
    var allowsEarlyRetry: Bool { self != .tooManyRequests && self != .uploading && !waitsForAccess }
}

/// A failed try of a queued write that will be retried.
nonisolated struct PendingSyncFailure: Equatable, Sendable {
    let kind: PendingSyncFailureKind
    let description: String
    /// The try ran out of its time limit. The store counts these.
    var timedOut = false
    /// The server refused the try because the couple has no subscription.
    var subscriptionEnded = false
    /// An earlier try may have reached the server, so this one counts.
    var keepsAttempt = false

    private static let withoutAnswer: Set<URLError.Code> = [
        .timedOut, .cannotConnectToHost, .cannotFindHost, .dnsLookupFailed
    ]

    init(kind: PendingSyncFailureKind, description: String, timedOut: Bool = false) {
        self.kind = kind
        self.description = description
        self.timedOut = timedOut
    }

    init(_ error: any Error) {
        kind = if error is UploadCutShort {
            .cutShort
        } else if PaeoniaFailure(error) == .offline {
            .offline
        } else {
            (error as? URLError).map { Self.withoutAnswer.contains($0.code) } == true ? .noAnswer : .other
        }
        description = error.logDescription
    }

    static let retryLater = PendingSyncFailure(kind: .waiting, description: "Retry later")
    static let tooManyRequests = PendingSyncFailure(kind: .tooManyRequests, description: "Too many requests")

    static func awaitingAccess(afterSending: Bool, subscriptionEnded: Bool = false) -> Self {
        var failure = Self(kind: afterSending ? .interrupted : .awaitingAccess, description: "Waiting for access")
        failure.subscriptionEnded = subscriptionEnded
        return failure
    }

    /// The server has nothing of a write whose files are on their way, so it still counts as never tried.
    static func uploading(after operation: PendingSyncOperationSnapshot) -> Self {
        var failure = Self(kind: .uploading, description: "Uploading")
        failure.keepsAttempt = operation.lastFailureKind == .interrupted
        return failure
    }

    /// Nothing has gone wrong while files are on their way.
    var lastError: String? { kind == .uploading ? nil : description }

    func attemptCount(after status: SyncPendingOperationStatus, current: Int) -> Int {
        guard status == .sending, kind.waitsForAccess || (kind == .uploading && !keepsAttempt) else { return current }
        return max(0, current - 1)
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

    /// The subscription was out while this waited, and it is a day since the person wrote it. Words that old may not
    /// fit any more, so whether they still go is up to the person. Without a lapse a write waits as long as it has to.
    nonisolated func hasMissedItsDay(now: Date = Date()) -> Bool {
        waitedForSubscription && now.timeIntervalSince(operation.localCreatedAt) >= 24 * 60 * 60
    }

    /// A chat message that no longer goes by itself, after a try whose answer was lost. The partner can have it.
    nonisolated var mayHaveArrivedBeforeItsDayPassed: Bool {
        switch operationKind {
        case .createChatThreadWithMessage, .sendThreadMessage, .declineCallWithReply:
            hasBeenAttempted && hasMissedItsDay()
        default: false
        }
    }

    /// Without a network nothing leaves the phone, so a new memory or chat message still counts as never tried. The
    /// person can delete it without anyone seeing it.
    nonisolated var staysUntriedOffline: Bool {
        guard !hasBeenAttempted else { return false }
        return switch operationKind {
        case .createMemory: true
        // A message whose day has passed is marked as not sent, which needs no network.
        case .createChatThreadWithMessage, .sendThreadMessage: !hasMissedItsDay()
        default: false
        }
    }

    /// "Try again" sends this write with the next run, instead of when its delay ends.
    nonisolated var canRetryEarly: Bool {
        status == .failedRetryable && lastFailureKind?.allowsEarlyRetry != false
    }

    /// The last try failed on what may be a working connection. A write that
    /// waits behind an earlier one and a phone with no connection do not count.
    nonisolated var failedWhileOnline: Bool {
        lastFailureKind == .other || lastFailureKind == .noAnswer || lastFailureKind == .cutShort
    }

    /// What the person sent after this write waits for it, so everything arrives in the order it was sent. That ends
    /// when the write is through, and when the server has refused it a few times and may never take it.
    nonisolated func goes(before other: PendingSyncOperationSnapshot) -> Bool {
        guard wasMade(before: other) else { return false }
        return switch lastFailureKind {
        case .other: attemptCount < 3
        // That can take hours.
        case .tooManyRequests: false
        // Nil is a write that is new, is sending now, or was sending when the app closed.
        case .uploading, .cutShort, .offline, .noAnswer, .waiting, .awaitingAccess, .interrupted, nil: true
        }
    }

    /// The last try was stopped halfway, so it may not have started all of its files.
    nonisolated var wasInterrupted: Bool { status == .retrying || lastFailureKind == .interrupted }

    private nonisolated func wasMade(before other: PendingSyncOperationSnapshot) -> Bool {
        (operation.localCreatedAt, operation.clientSequence)
            < (other.operation.localCreatedAt, other.operation.clientSequence)
    }
}
