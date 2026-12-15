import Foundation

extension PendingSyncOperationSnapshot {
    /// Pull to refresh retries everything. Startup, foreground and reconnection
    /// also retry writes waiting on connectivity or account access. The timer
    /// and new local writes honor the delay to avoid a loop while still locked.
    nonisolated func waitsForItsRetry(in reason: SyncRequestReason, at now: Date) -> Bool {
        guard reason != .manualRefresh,
              status == .failedRetryable,
              reason == .localChange || (lastFailureKind != .offline && lastFailureKind?.waitsForAccess != true),
              let nextRetryAt
        else {
            return false
        }
        return nextRetryAt > now
    }
}

nonisolated struct PendingSyncOperationRetryPolicy: Equatable, Sendable {
    /// A write older than this stops retrying after a failure that is not a lost
    /// connection, and shows as not sent.
    let maximumAgeSeconds: TimeInterval?
    let baseDelaySeconds: TimeInterval
    let maximumDelaySeconds: TimeInterval
    /// Floor delay for `53300` rate-limit responses so transient retries stay fast without
    /// hammering an exhausted server bucket.
    let rateLimitBaseDelaySeconds: TimeInterval
    /// A write that ran out of its time limit this many times with the app in front shows as
    /// not sent. The limit already allows a slow connection, so trying more only spends data
    /// again.
    let maximumTimeouts: Int

    init(
        maximumAgeSeconds: TimeInterval? = 24 * 60 * 60,
        baseDelaySeconds: TimeInterval = 3,
        // Fast initial backoff (1.5-3s, 3-6s, 6-12s...) recovers immediately after a brief
        // tunnel or flaky cell blip, capping at two minutes while offline.
        maximumDelaySeconds: TimeInterval = 120,
        rateLimitBaseDelaySeconds: TimeInterval = 60,
        maximumTimeouts: Int = 3
    ) {
        self.maximumAgeSeconds = maximumAgeSeconds
        self.baseDelaySeconds = baseDelaySeconds
        self.maximumDelaySeconds = maximumDelaySeconds
        self.rateLimitBaseDelaySeconds = rateLimitBaseDelaySeconds
        self.maximumTimeouts = maximumTimeouts
    }

    func hasTimedOutTooOften(_ timeouts: Int) -> Bool {
        timeouts >= maximumTimeouts
    }

    /// Age alone never ends a write on its first tries, so one bad response after a
    /// long time offline does not discard it.
    func shouldMarkTerminal(attemptNumber: Int, createdAt: Date, now: Date) -> Bool {
        guard let maximumAgeSeconds else { return false }
        return attemptNumber > 3 && now.timeIntervalSince(createdAt) >= maximumAgeSeconds
    }

    /// A disconnected phone waits longer between timer retries. A reconnect can still
    /// send immediately. Other failures use the short backoff for transient errors.
    func nextRetryDate(
        attemptNumber: Int, now: Date, failure: PendingSyncFailureKind = .other, scale: Double = .random(in: 0.5...1)
    ) -> Date {
        let base = failure == .offline ? max(60, baseDelaySeconds) : baseDelaySeconds
        let seconds = delay(attemptNumber, base: base, maximum: maximumDelaySeconds)
        return now.addingTimeInterval(seconds * scale)
    }

    /// A hold refunds the attempt. Keep a locked account from polling at the first
    /// network retry interval indefinitely. Foreground and reconnect still resume immediately.
    func nextAccessRetryDate(attemptNumber: Int, now: Date) -> Date {
        let seconds = delay(attemptNumber, base: 60, maximum: 300)
        return now.addingTimeInterval(seconds * Double.random(in: 0.5...1))
    }

    /// A rate-limited write must wait at least its full delay before spending the account's budget again.
    func nextRateLimitRetryDate(attemptNumber: Int, now: Date, scale: Double = .random(in: 1...1.5)) -> Date {
        let seconds = delay(
            attemptNumber,
            base: max(baseDelaySeconds, rateLimitBaseDelaySeconds),
            maximum: max(maximumDelaySeconds, 300)
        )
        return now.addingTimeInterval(seconds * scale)
    }

    private func delay(_ attemptNumber: Int, base: TimeInterval, maximum: TimeInterval) -> TimeInterval {
        guard baseDelaySeconds > 0 else { return 0 }
        let exponent = min(max(0, attemptNumber - 1), 10)
        return min(base * pow(2.0, Double(exponent)), maximum)
    }
}

extension SyncPendingOperationKind {
    /// Keep dependent operations in creation order within each priority.
    fileprivate nonisolated var drainPriority: Int {
        switch self {
        case .postStory,
             .createMemory, .updateMemory, .setMemoryPlace, .hideMemory,
             .upsertMemoryNote, .deleteMemoryNote, .attachMemoryMedia, .removeMemoryMedia:
            1
        case .updateLatestPartnerLocation:
            // Consent changes stay interactive so a large upload cannot delay a withdrawal.
            2
        default:
            0
        }
    }
}

extension PendingSyncOperationPersisting {
    func nextReadyBatch(
        ownerUserID: UUID, reason: SyncRequestReason, now: Date, batchSize: Int, excluding seen: Set<UUID>
    ) async throws -> [PendingSyncOperationSnapshot] {
        let limit = seen.count + batchSize
        let fetched = try await readyOperations(
            ownerUserID: ownerUserID,
            limit: batchSize >= 25 ? max(limit, 100) : limit,
            now: reason == .localChange ? now : .distantFuture
        )
        // Swift's stable sort preserves the store's ordering for equal priorities.
        return fetched.filter { !seen.contains($0.operation.id) }.sorted {
            ($0.operationKind?.drainPriority ?? 0) < ($1.operationKind?.drainPriority ?? 0)
        }
    }
}
