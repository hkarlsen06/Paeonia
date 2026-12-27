import Foundation

nonisolated enum LocalPrivacyPurgeScope: Codable, Equatable, Sendable {
    case departingUser
    case relationshipAccessHidden
    case relationshipContentPurged(clearAccessSnapshot: Bool)
}

nonisolated protocol LocalPrivacyPurging: Sendable {
    @discardableResult
    func purge(
        ownerUserID: UUID,
        scope: LocalPrivacyPurgeScope
    ) async -> LocalPrivacyPurgeResult

    @discardableResult
    func retryPendingPurges() async -> LocalPrivacyPurgeRetryResult
}

extension LocalPrivacyPurging {
    @discardableResult
    // swiftlint:disable:next async_without_await
    func retryPendingPurges() async -> LocalPrivacyPurgeRetryResult {
        .completed
    }
}

nonisolated protocol LocalPrivateContentPurging: Sendable {
    func purge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) async
    func removePrivateFiles(
        _ group: LocalPrivateFileGroup, ownerUserID: UUID, scope: LocalPrivacyPurgeScope
    ) async throws
}

/// Root, the relationship feed and the timer can drain the same ledger. Serialize
/// the whole pass, including its awaits, so a caller cannot start a new session
/// while a second copy of an old deletion is still running.
private actor LocalPrivacyPurgeQueue {
    static let shared = LocalPrivacyPurgeQueue()
    private var busy = false
    private var waiting: [CheckedContinuation<Void, Never>] = []

    func perform<Result: Sendable>(_ operation: @Sendable () async -> Result) async -> Result {
        if busy {
            await withCheckedContinuation { waiting.append($0) }
        }
        busy = true
        defer {
            if waiting.isEmpty {
                busy = false
            } else {
                waiting.removeFirst().resume()
            }
        }
        return await operation()
    }
}

actor LocalPrivacyPurgeService: LocalPrivacyPurging {
    private let recordStore: any LocalPrivacyRecordPurging
    private var privateContentPurgerStorage: (any LocalPrivateContentPurging)?
    private let entityIndex: any SiriEntityIndexClearing
    private let retryStore: any LocalPrivacyPurgeRetryStoring
    private let retryDelay: Duration
    private let automaticallyRetry: Bool
    private var scheduledRetry: Task<Void, Never>?
    private var volatileRetryRequests: [UUID: LocalPrivacyPurgeRequest] = [:]
    private let spotlightDeadline: Duration
    /// A Spotlight removal that outlived `spotlightDeadline`, and the requests queued when it
    /// started. Launch, sign-in and every later purge wait on this queue, so meanwhile their
    /// Spotlight steps stay queued but hold up nothing.
    private var stalledSpotlightRemoval: (removal: SiriEntityRemovalStalled, covers: [LocalPrivacyPurgeRequest])?

    init(
        recordStore: any LocalPrivacyRecordPurging,
        privateContentPurger: (any LocalPrivateContentPurging)? = nil,
        entityIndex: any SiriEntityIndexClearing = SiriEntityIndexer.shared,
        retryStore: any LocalPrivacyPurgeRetryStoring = UserDefaultsLocalPrivacyPurgeRetryStore.shared,
        retryDelay: Duration = .seconds(30),
        spotlightDeadline: Duration = .seconds(1),
        automaticallyRetry: Bool = true
    ) {
        self.recordStore = recordStore
        self.privateContentPurgerStorage = privateContentPurger
        self.entityIndex = entityIndex
        self.retryStore = retryStore
        self.retryDelay = retryDelay
        self.spotlightDeadline = spotlightDeadline
        self.automaticallyRetry = automaticallyRetry
    }

    private func resolvedPrivateContentPurger() -> any LocalPrivateContentPurging {
        if let privateContentPurgerStorage {
            return privateContentPurgerStorage
        }
        let purger = LiveLocalPrivateContentPurger()
        privateContentPurgerStorage = purger
        return purger
    }

    @discardableResult
    func purge(
        ownerUserID: UUID,
        scope: LocalPrivacyPurgeScope
    ) async -> LocalPrivacyPurgeResult {
        await LocalPrivacyWriteGuard.shared.startPurge(
            ownerUserID: ownerUserID, keepsOwnWork: scope == .relationshipAccessHidden
        )
        return await LocalPrivacyPurgeQueue.shared.perform {
            await self.startPurge(ownerUserID: ownerUserID, scope: scope)
        }
    }

    private func startPurge(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) async -> LocalPrivacyPurgeResult {
        await MediaAlternativeCacheWrites.shared.clear(ownerUserID: ownerUserID)
        var request = LocalPrivacyPurgeRequest(ownerUserID: ownerUserID, scope: scope)
        if let previous = volatileRetryRequests.removeValue(forKey: ownerUserID) {
            request = previous.merging(request)
        }
        let persisted: Bool
        do {
            request = try await retryStore.enqueue(request)
            persisted = true
        } catch {
            persisted = false
        }

        await resolvedPrivateContentPurger().purge(ownerUserID: ownerUserID, scope: scope)
        await MainActor.run {
            SiriAppContext.shared.messageDraft = nil
            SiriAppContext.shared.dailyChallenge = nil
        }
        if await attempt(request, persisted: persisted) {
            return .completed
        }
        scheduleRetryIfNeeded()
        return persisted ? .recordsPendingRetry : .recordsFailedWithoutDurableRetry
    }

    @discardableResult
    func retryPendingPurges() async -> LocalPrivacyPurgeRetryResult {
        await LocalPrivacyPurgeQueue.shared.perform { await self.drain() }
    }

    private func drain() async -> LocalPrivacyPurgeRetryResult {
        for request in Array(volatileRetryRequests.values) {
            _ = await attempt(request, persisted: false)
        }

        do {
            for request in try await retryStore.pendingRequests() {
                _ = await attempt(request, persisted: true)
            }
            let pending = try await retryStore.pendingRequests() + Array(volatileRetryRequests.values)
            if pending.isEmpty {
                return .completed
            }
            if !pending.contains(where: holdsUpPurge) {
                return .completed
            }
        } catch {
            // An unreadable ledger may still have pending work.
        }
        scheduleRetryIfNeeded()
        return .recordsPendingRetry
    }

    private func attempt(_ request: LocalPrivacyPurgeRequest, persisted: Bool) async -> Bool {
        var pending = request.pending
        for step in LocalPrivacyPurgeRequest.Step.allCases {
            guard let scope = pending[step] else { continue }
            do {
                switch step {
                case .files(let group):
                    try await resolvedPrivateContentPurger().removePrivateFiles(
                        group, ownerUserID: request.ownerUserID, scope: scope
                    )
                case .records:
                    try await removeRecords(ownerUserID: request.ownerUserID, scope: scope)
                case .spotlight:
                    try await removeSpotlightEntities(for: request)
                }
                pending[step] = nil
            } catch {
                // A failed deletion must not prevent the other independent ones.
                continue
            }
        }
        let remaining = request.remaining(pending)
        guard persisted else {
            volatileRetryRequests[request.ownerUserID] = remaining
            return !holdsUpPurge(remaining)
        }
        do {
            try await retryStore.replace(request, with: remaining)
            return !holdsUpPurge(try await retryStore.request(for: request.ownerUserID))
        } catch {
            return false
        }
    }

    /// Whether `request` still has work the purge must finish before it counts as done. A
    /// Spotlight removal that stalled is retried once it answers instead.
    private func holdsUpPurge(_ request: LocalPrivacyPurgeRequest?) -> Bool {
        guard let request else { return false }
        return stalledSpotlightRemoval == nil || request.pending.keys.contains { $0 != .spotlight }
    }

    private func removeSpotlightEntities(for request: LocalPrivacyPurgeRequest) async throws {
        if let stalledSpotlightRemoval { throw stalledSpotlightRemoval.removal }
        do {
            try await entityIndex.removeAllEntities(within: spotlightDeadline)
        } catch let stalled as SiriEntityRemovalStalled {
            // Only a purge changes the ledger, and this one holds the queue.
            let queued = (try? await retryStore.pendingRequests()) ?? []
            stalledSpotlightRemoval = (stalled, [request] + queued + volatileRetryRequests.values)
            Task { [weak self] in
                let succeeded = (try? await stalled.removal.value) != nil
                guard let self else { return }
                await LocalPrivacyPurgeQueue.shared.perform {
                    await self.endStalledSpotlightRemoval(succeeded: succeeded)
                }
            }
            throw stalled
        }
    }

    /// A late success finishes the Spotlight step of the requests queued when the removal
    /// started. Another removal would stall the same way and empty the next person's index.
    private func endStalledSpotlightRemoval(succeeded: Bool) async {
        guard let covers = stalledSpotlightRemoval?.covers else { return }
        stalledSpotlightRemoval = nil
        if succeeded {
            func isCovered(_ request: LocalPrivacyPurgeRequest) -> Bool {
                covers.contains { $0.isSameRequest(as: request) }
            }
            for (owner, request) in volatileRetryRequests where isCovered(request) {
                volatileRetryRequests[owner] = request.finishingSpotlight
            }
            for request in (try? await retryStore.pendingRequests()) ?? [] where isCovered(request) {
                try? await retryStore.replace(request, with: request.finishingSpotlight)
            }
        }
        scheduleRetryIfNeeded()
    }

    private func removeRecords(ownerUserID: UUID, scope: LocalPrivacyPurgeScope) async throws {
        switch scope {
        case .departingUser:
            try await recordStore.purgeDepartingUser(ownerUserID: ownerUserID)
        case .relationshipAccessHidden:
            try await recordStore.hideRelationshipAccess(ownerUserID: ownerUserID)
        case let .relationshipContentPurged(clearAccessSnapshot):
            try await recordStore.purgeRelationshipContent(
                ownerUserID: ownerUserID,
                clearAccessSnapshot: clearAccessSnapshot
            )
        }
    }

    private func scheduleRetryIfNeeded() {
        guard automaticallyRetry, scheduledRetry == nil else {
            return
        }
        scheduledRetry = Task { [weak self, retryDelay] in
            try? await Task.sleep(for: retryDelay)
            guard !Task.isCancelled else {
                return
            }
            await self?.runScheduledRetry()
        }
    }

    private func runScheduledRetry() async {
        scheduledRetry = nil
        _ = await retryPendingPurges()
    }
}

actor NoOpLocalPrivacyPurger: LocalPrivacyPurging {
    func purge(
        ownerUserID: UUID,
        scope: LocalPrivacyPurgeScope
    ) -> LocalPrivacyPurgeResult {
        .completed
    }
}
