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
    private let privateContentPurger: any LocalPrivateContentPurging
    private let entityIndex: any SiriEntityIndexClearing
    private let retryStore: any LocalPrivacyPurgeRetryStoring
    private let retryDelay: Duration
    private let automaticallyRetry: Bool
    private var scheduledRetry: Task<Void, Never>?
    private var volatileRetryRequests: [UUID: LocalPrivacyPurgeRequest] = [:]

    init(
        recordStore: any LocalPrivacyRecordPurging,
        privateContentPurger: any LocalPrivateContentPurging = LiveLocalPrivateContentPurger(),
        entityIndex: any SiriEntityIndexClearing = SiriEntityIndexer.shared,
        retryStore: any LocalPrivacyPurgeRetryStoring = UserDefaultsLocalPrivacyPurgeRetryStore.shared,
        retryDelay: Duration = .seconds(30),
        automaticallyRetry: Bool = true
    ) {
        self.recordStore = recordStore
        self.privateContentPurger = privateContentPurger
        self.entityIndex = entityIndex
        self.retryStore = retryStore
        self.retryDelay = retryDelay
        self.automaticallyRetry = automaticallyRetry
    }

    @discardableResult
    func purge(
        ownerUserID: UUID,
        scope: LocalPrivacyPurgeScope
    ) async -> LocalPrivacyPurgeResult {
        LocalPrivacyWriteGuard.shared.invalidate(ownerUserID: ownerUserID)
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

        await privateContentPurger.purge(ownerUserID: ownerUserID, scope: scope)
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
            if try await retryStore.pendingRequests().isEmpty, volatileRetryRequests.isEmpty {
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
                    try await privateContentPurger.removePrivateFiles(
                        group, ownerUserID: request.ownerUserID, scope: scope
                    )
                case .records:
                    try await removeRecords(ownerUserID: request.ownerUserID, scope: scope)
                case .spotlight:
                    try await entityIndex.removeAllEntities()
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
            return remaining == nil
        }
        do {
            try await retryStore.replace(request, with: remaining)
            return try await retryStore.request(for: request.ownerUserID) == nil
        } catch {
            return false
        }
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
