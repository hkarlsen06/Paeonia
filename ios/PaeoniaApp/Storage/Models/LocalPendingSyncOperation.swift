import Foundation
import SwiftData

@Model
final class LocalPendingSyncOperation {
    @Attribute(.unique) var clientOperationID: UUID
    var ownerUserID: UUID
    var clientID: UUID
    var clientSequence: Int64
    var localCreatedAt: Date
    var operationKindRawValue: String
    var idempotencyScope: String
    var requestHash: Data?
    @Attribute(.externalStorage) var requestData: Data?
    var statusRawValue: String
    var attemptCount: Int
    var lastAttemptAt: Date?
    var nextRetryAt: Date?
    var lastError: String?
    var lastFailureKindRawValue: String?
    var completedAt: Date?
    var timedOutAttempts = 0
    /// The couple had no subscription for a while as this waited here (`hasMissedItsDay`).
    var waitedForSubscription = false

    init(
        ownerUserID: UUID,
        operation: SyncClientOperation,
        operationKind: SyncPendingOperationKind,
        idempotencyScope: String,
        requestHash: Data? = nil,
        requestData: Data? = nil,
        status: SyncPendingOperationStatus = .queued
    ) {
        self.clientOperationID = operation.id
        self.ownerUserID = ownerUserID
        self.clientID = operation.clientID
        self.clientSequence = operation.clientSequence
        self.localCreatedAt = operation.localCreatedAt
        self.operationKindRawValue = operationKind.rawValue
        self.idempotencyScope = idempotencyScope
        self.requestHash = requestHash
        self.requestData = requestData
        self.statusRawValue = status.rawValue
        self.attemptCount = 0
    }

    var operationKind: SyncPendingOperationKind? {
        get { SyncPendingOperationKind(rawValue: operationKindRawValue) }
        set { operationKindRawValue = newValue?.rawValue ?? operationKindRawValue }
    }

    var lastFailureKind: PendingSyncFailureKind? {
        lastFailureKindRawValue.flatMap(PendingSyncFailureKind.init(rawValue:))
    }

    var status: SyncPendingOperationStatus {
        get { SyncPendingOperationStatus(rawValue: statusRawValue) ?? .queued }
        set { statusRawValue = newValue.rawValue }
    }

    var operationEnvelope: SyncClientOperation {
        SyncClientOperation(
            id: clientOperationID,
            clientID: clientID,
            clientSequence: clientSequence,
            localCreatedAt: localCreatedAt
        )
    }

    func markSending(at date: Date = Date()) {
        status = .sending
        attemptCount += 1
        lastAttemptAt = date
        lastError = nil
        lastFailureKindRawValue = nil
    }

    func markRetryableFailure(
        _ failure: PendingSyncFailure,
        nextRetryAt: Date?,
        at date: Date = Date()
    ) {
        status = .failedRetryable
        lastAttemptAt = date
        self.nextRetryAt = nextRetryAt
        lastError = failure.description
        lastFailureKindRawValue = failure.kind.rawValue
        if failure.timedOut { timedOutAttempts += 1 }
        if failure.subscriptionEnded { waitedForSubscription = true }
    }

    func markTerminalFailure(_ errorDescription: String, at date: Date = Date()) {
        status = .failedTerminal
        forgetFinishedLocation()
        lastAttemptAt = date
        lastError = errorDescription
        lastFailureKindRawValue = nil
    }

    func markRefused(_ errorDescription: String, at date: Date = Date()) {
        status = .refused
        lastAttemptAt = date
        nextRetryAt = nil
        lastError = errorDescription
        lastFailureKindRawValue = nil
    }

    /// The server answered a refused write, so it never made anything of it. The next try is a first
    /// try, however long the write has been here (`mustConfirmDelivery`). Earlier versions gave up on one.
    func requeue() {
        if status == .refused || status == .failedTerminal {
            attemptCount = 0
            timedOutAttempts = 0
            lastError = nil
        }
        status = .queued
        nextRetryAt = nil
    }

    func markSucceeded(at date: Date = Date()) {
        status = .succeeded
        forgetFinishedLocation()
        completedAt = date
        lastAttemptAt = date
        nextRetryAt = nil
        lastError = nil
        lastFailureKindRawValue = nil
    }

    /// The previous build duplicated the map coordinates in queued and interrupted uploads.
    func removeLegacyCoordinates() throws {
        guard operationKind == .updateLatestPartnerLocation else { return }
        guard status != .succeeded, status != .failedTerminal, status != .unconfirmed, status != .refused else {
            forgetFinishedLocation()
            return
        }
        guard let requestData,
              let reference = try? JSONDecoder().decode(LatestLocationReference.self, from: requestData) else {
            markTerminalFailure("Unreadable location reference")
            return
        }
        let pointer = try JSONEncoder().encode(reference)
        if pointer != requestData { self.requestData = pointer }
        if requestHash != nil { requestHash = nil }
    }

    /// Superseded, cancelled and rejected fixes never enter the normal failure retention period.
    private func forgetFinishedLocation() {
        guard operationKind == .updateLatestPartnerLocation else { return }
        requestData = nil
        requestHash = nil
    }
}
