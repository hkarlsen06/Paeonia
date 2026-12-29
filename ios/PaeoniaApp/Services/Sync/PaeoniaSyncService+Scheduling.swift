import Foundation
import os

extension PaeoniaSyncService {
    nonisolated private static let logger = Logger(subsystem: "no.paeonia.app", category: "Sync")

    /// Sign-out calls this before it leaves Clerk, while requests still carry
    /// the account's token, so writes that can still go out are not purged.
    /// Returns once the run finishes or `timeout` passes, whichever is first.
    /// A run still going then keeps sending until `resetForUserChange` stops it. So does a file
    /// that is on its way.
    func flushPendingWrites(timeout: Duration) async {
        guard session != nil else {
            return
        }

        let (done, signal) = AsyncStream<Void>.makeStream()
        Task {
            await sendUntilNothingIsUnderway(within: timeout)
            signal.finish()
        }
        let deadline = Task {
            try? await Task.sleep(for: timeout)
            signal.finish()
        }
        for await _ in done {}
        deadline.cancel()
    }

    /// Sends what waits, and again each time files have arrived, until iOS has none left to send. A run that
    /// is going when `limit` passes goes on to its end. An app without a screen waits only for files that need it
    /// awake, and iOS may not wake it again for a long time. So what fails there gets a few more tries at once.
    func sendUntilNothingIsUnderway(within limit: Duration, isClosed: Bool = false) async {
        let deadline = ContinuousClock.now + limit
        var pauses: [Duration] = isClosed ? [.seconds(3), .seconds(6), .seconds(10)] : []
        // Before the first run, so an upload that ends during it is not missed.
        var ends = transfers?.ends(for: limit).makeAsyncIterator()
        while true {
            let endings = transfers?.endings
            // A woken app may have a connection that the last try didn't have.
            _ = await runOnce(reason: isClosed ? .reconnected : .localChange)
            guard let transfers, let owner = session?.userID else { return }
            let isUnderway = isClosed ? transfers.isHurrying : !transfers.operationsUnderway(owner: owner).isEmpty
            // One that ended too late for this run gets another.
            if isUnderway || transfers.endings != endings {
                guard await ends?.next() != nil else { return }
            } else {
                guard let pause = pauses.first, ContinuousClock.now + pause < deadline, await hasFailedWrites(),
                      (try? await Task.sleep(for: pause)) != nil else { return }
                pauses.removeFirst()
            }
        }
    }

    private func hasFailedWrites() async -> Bool {
        guard let owner = session?.userID else { return false }
        return (try? await pendingOperationStore.nextPendingOperationDate(
            ownerUserID: owner, now: Date(), besides: transfers?.waiting ?? []
        )) != nil
    }

    func runOnce(reason: SyncRequestReason) async -> SyncRunResult {
        guard runLock == .free else {
            logCoalesced(reason, trigger: "once")
            requestFollowUp(for: reason)
            await waitForActiveRunToFinish()
            return .coalesced()
        }

        guard let session else {
            return .skippedNoSession()
        }

        hasStarted = true
        followUpReason = nil
        runLock = .run
        let generation = sessionGeneration
        let scheduleGeneration = self.scheduleGeneration

        Self.logger.notice("Sync run started: \(reason.rawValue, privacy: .public) (once)")
        let started = ContinuousClock.now
        let result = await drainSyncRuns(
            startingReason: reason,
            session: session,
            sessionGeneration: generation,
            scheduleGeneration: scheduleGeneration
        )
        logRunFinished(reason, result: result, started: started, trigger: "once")
        guard generation == sessionGeneration,
              scheduleGeneration == self.scheduleGeneration,
              self.session == session else {
            return result
        }
        releaseRunLock()

        if result.status != .cancelled {
            await scheduleRetryIfNeeded(after: result)
        }

        return result
    }

    func connectionCameBack() {
        guard hasStarted else {
            return
        }
        scheduleSync(reason: .reconnected)
    }

    private func requestFollowUp(for reason: SyncRequestReason) {
        switch reason {
        case .reconnected:
            followUpReason = .reconnected
        case .localChange:
            followUpReason = followUpReason ?? .localChange
        case .startup, .foreground, .manualRefresh:
            break
        }
    }

    func scheduleSync(reason: SyncRequestReason) {
        guard runLock == .free else {
            logCoalesced(reason, trigger: "scheduled")
            requestFollowUp(for: reason)
            return
        }

        guard let session else {
            return
        }

        runLock = .run
        followUpReason = nil
        scheduleGeneration &+= 1
        let generation = scheduleGeneration
        let sessionGeneration = self.sessionGeneration
        scheduledTask?.cancel()
        retryTask?.cancel()
        retryTask = nil
        scheduledTask = Task {
            await drainScheduledSync(
                reason: reason,
                session: session,
                sessionGeneration: sessionGeneration,
                scheduleGeneration: generation
            )
        }
    }

    private func drainScheduledSync(
        reason: SyncRequestReason,
        session: SyncSession,
        sessionGeneration: UInt64,
        scheduleGeneration: UInt64
    ) async {
        Self.logger.notice("Sync run started: \(reason.rawValue, privacy: .public) (scheduled)")
        let started = ContinuousClock.now
        let result = await drainSyncRuns(
            startingReason: reason,
            session: session,
            sessionGeneration: sessionGeneration,
            scheduleGeneration: scheduleGeneration
        )
        logRunFinished(reason, result: result, started: started, trigger: "scheduled")
        finishScheduledSync(
            session: session,
            sessionGeneration: sessionGeneration,
            scheduleGeneration: scheduleGeneration
        )

        if result.status != .cancelled,
           !Task.isCancelled,
           sessionGeneration == self.sessionGeneration,
           session == self.session {
            await scheduleRetryIfNeeded(after: result)
        }
    }

    /// Stop, a session change and a privacy purge move `scheduleGeneration` on, which ends
    /// the run's hold on the lock even when they cannot cancel its caller.
    func drainSyncRuns(
        startingReason: SyncRequestReason,
        session: SyncSession,
        sessionGeneration: UInt64,
        scheduleGeneration: UInt64
    ) async -> SyncRunResult {
        var nextReason = startingReason
        var lastResult: SyncRunResult?

        while true {
            guard sessionGeneration == self.sessionGeneration,
                  scheduleGeneration == self.scheduleGeneration,
                  session == self.session else {
                return lastResult ?? SyncRunResult.cancelled()
            }

            if shouldSkipForInterval(reason: nextReason, now: Date()) {
                return lastResult ?? .skippedInterval()
            }

            let result = await runPipeline(reason: nextReason, session: session)
            lastResult = result

            if Task.isCancelled {
                return result
            }

            guard let followUpReason else {
                return result
            }
            self.followUpReason = nil
            nextReason = followUpReason
        }
    }

    private func finishScheduledSync(
        session: SyncSession,
        sessionGeneration: UInt64,
        scheduleGeneration: UInt64
    ) {
        guard scheduleGeneration == self.scheduleGeneration,
              sessionGeneration == self.sessionGeneration,
              session == self.session else {
            return
        }

        scheduledTask = nil
        releaseRunLock()
    }

    func finishSessionTransition(
        session: SyncSession?,
        sessionGeneration: UInt64,
        scheduleGeneration: UInt64
    ) {
        guard sessionGeneration == self.sessionGeneration,
              scheduleGeneration == self.scheduleGeneration,
              session == self.session else {
            return
        }

        scheduledTask = nil
        releaseRunLock()

        if hasStarted, session != nil {
            scheduleSync(reason: .startup)
        }
    }

    func quiesceActiveWorkForPrivacyPurge() async {
        if runLock == .privacyPurge {
            await waitForActiveRunToFinish()
        }

        let scheduledRun = scheduledTask
        let runningPipelines = Array(activePipelineTasks.values)
        scheduleGeneration &+= 1
        scheduledRun?.cancel()
        retryTask?.cancel()
        retryTask = nil
        runningPipelines.forEach { $0.cancel() }
        runLock = .privacyPurge
        followUpReason = nil

        for pipeline in runningPipelines {
            _ = await pipeline.value
        }
        if let scheduledRun {
            await scheduledRun.value
        }

        scheduledTask = nil
    }

    func finishPrivacyPurgeQuiescence() {
        runLock = .free
        resumeActiveRunWaiters()
    }

    func releaseRunLock() {
        guard runLock == .run || runLock == .handover else {
            return
        }
        runLock = .free
        resumeActiveRunWaiters()
    }

    func waitForActiveRunToFinish() async {
        guard runLock != .free else {
            return
        }

        await withCheckedContinuation { continuation in
            activeRunWaiters.append(continuation)
        }
    }

    func resumeActiveRunWaiters() {
        let waiters = activeRunWaiters
        activeRunWaiters.removeAll()
        for waiter in waiters {
            waiter.resume()
        }
    }

    func scheduleRetryIfNeeded(after result: SyncRunResult) async {
        guard runLock == .free, hasStarted, let session else {
            return
        }

        let now = Date()
        var retryDates: [Date] = []
        if let nextRetryAt = try? await pendingOperationStore.nextPendingOperationDate(
            ownerUserID: session.userID,
            now: now,
            besides: transfers?.waiting ?? []
        ) {
            retryDates.append(nextRetryAt)
        }

        if result.status == .failed {
            retryDates.append(now.addingTimeInterval(failedRunRetryDelay))
        }

        guard let retryAt = retryDates.min() else {
            retryTask?.cancel()
            retryTask = nil
            return
        }

        scheduleRetry(at: retryAt, session: session, generation: scheduleGeneration)
    }

    private func scheduleRetry(at retryAt: Date, session: SyncSession, generation: UInt64) {
        let seconds = max(0, retryAt.timeIntervalSinceNow)
        Self.logger.notice("Sync retry scheduled in \(seconds, format: .fixed(precision: 1), privacy: .public) s")
        retryTask?.cancel()
        retryTask = Task { [weak self] in
            let delay = max(0, retryAt.timeIntervalSinceNow)
            if delay > 0 {
                try? await Task.sleep(for: .seconds(delay))
            }

            guard !Task.isCancelled else {
                return
            }

            await self?.runPendingOperationRetry(session: session, generation: generation)
        }
    }

    private func runPendingOperationRetry(session: SyncSession, generation: UInt64) {
        guard generation == scheduleGeneration,
              hasStarted,
              self.session == session
        else {
            return
        }

        retryTask = nil
        scheduleSync(reason: .localChange)
    }

    private func shouldSkipForInterval(reason: SyncRequestReason, now: Date) -> Bool {
        guard reason == .foreground else {
            return false
        }

        if let lastForegroundSyncAt,
           now.timeIntervalSince(lastForegroundSyncAt) < minimumForegroundSyncInterval {
            return true
        }

        lastForegroundSyncAt = now
        return false
    }

    private func logCoalesced(_ reason: SyncRequestReason, trigger: StaticString) {
        Self.logger.notice("""
            Sync request coalesced: \(reason.rawValue, privacy: .public), \
            lock \(String(describing: self.runLock), privacy: .public) (\(trigger, privacy: .public))
            """)
    }

    private func logRunFinished(
        _ reason: SyncRequestReason,
        result: SyncRunResult,
        started: ContinuousClock.Instant,
        trigger: StaticString
    ) {
        let milliseconds = Int(started.duration(to: .now) / .milliseconds(1))
        Self.logger.notice("""
            Sync run finished: \(reason.rawValue, privacy: .public) \
            \(String(describing: result.status), privacy: .public) in \(milliseconds, privacy: .public) ms \
            (\(trigger, privacy: .public))
            """)
    }
}
