import Foundation

nonisolated enum SyncRunLock: Equatable, Sendable {
    case free
    case run
    case handover
    case privacyPurge
}

actor PaeoniaSyncService: PaeoniaSyncing {
    let streams: [any SyncStream]
    let stateStore: any SyncStatePersisting
    let pendingOperationStore: any PendingSyncOperationPersisting
    private let localPrivacyPurger: any LocalPrivacyPurging
    let minimumForegroundSyncInterval: TimeInterval
    let failedRunRetryDelay: TimeInterval
    private let liveSync: (any LiveSyncCoordinating)?
    private let networkPaths: @Sendable () -> AsyncStream<NetworkPathSnapshot>
    /// The files that iOS sends for this queue.
    let transfers: UploadTransfers?

    var session: SyncSession?
    var hasStarted = false
    var runLock = SyncRunLock.free
    var followUpReason: SyncRequestReason?
    var activeRunWaiters: [CheckedContinuation<Void, Never>] = []
    var scheduledTask: Task<Void, Never>?
    var retryTask: Task<Void, Never>?
    private var connectionTask: Task<Void, Never>?
    private var transferTasks: [Task<Void, Never>] = []
    var activePipelineTasks: [UUID: Task<SyncRunResult, Never>] = [:]
    var scheduleGeneration: UInt64 = 0
    var sessionGeneration: UInt64 = 0
    var lastForegroundSyncAt: Date?

    init(
        streams: [any SyncStream] = [],
        stateStore: (any SyncStatePersisting)? = nil,
        pendingOperationStore: (any PendingSyncOperationPersisting)? = nil,
        accessSnapshotStore: (any AccessSyncSnapshotPersisting)? = nil,
        locationVisibilityStore: (any LocationVisibilitySnapshotPersisting)? = nil,
        ownLocationStore: (any OwnLocationSnapshotPersisting)? = nil,
        memoryStore: (any MemoryRecordPersisting)? = nil,
        privacyRecordStore: (any LocalPrivacyRecordPurging)? = nil,
        localPrivacyPurger: (any LocalPrivacyPurging)? = nil,
        pendingOperationHandlers: [any PendingSyncOperationHandling] = [],
        minimumForegroundSyncInterval: TimeInterval = 60,
        failedRunRetryDelay: TimeInterval = 5,
        liveSync: (any LiveSyncCoordinating)? = nil,
        networkPaths: @escaping @Sendable () -> AsyncStream<NetworkPathSnapshot> = NetworkPathSnapshot.updates,
        transfers: UploadTransfers? = nil
    ) {
        let needsDefaultStreamStores = streams.isEmpty
        && (
            accessSnapshotStore == nil
            || locationVisibilityStore == nil
            || ownLocationStore == nil
            || memoryStore == nil
        )
        let needsDefaultStores = stateStore == nil
            || pendingOperationStore == nil
            || needsDefaultStreamStores
            || (streams.isEmpty && privacyRecordStore == nil && localPrivacyPurger == nil)
        let fallbackStores = needsDefaultStores ? PaeoniaSyncServiceDefaults.makeStores() : nil
        let resolvedLocalPrivacyPurger = Self.resolveLocalPrivacyPurger(
            localPrivacyPurger,
            privacyRecordStore: privacyRecordStore ?? fallbackStores?.privacyRecordStore
        )

        if streams.isEmpty {
            self.streams = Self.makeDefaultStreams(
                accessSnapshotStore: accessSnapshotStore ?? fallbackStores?.accessSnapshotStore,
                locationVisibilityStore: locationVisibilityStore ?? fallbackStores?.locationVisibilityStore,
                ownLocationStore: ownLocationStore ?? fallbackStores?.ownLocationStore,
                memoryStore: memoryStore ?? fallbackStores?.memoryStore,
                pendingOperationHandlers: pendingOperationHandlers
            )
        } else {
            self.streams = streams
        }

        guard let resolvedStateStore = stateStore ?? fallbackStores?.stateStore,
            let resolvedPendingOperationStore = pendingOperationStore ?? fallbackStores?.pendingOperationStore else {
            preconditionFailure("PaeoniaSyncService requires sync state and pending operation stores")
        }

        self.stateStore = resolvedStateStore
        self.pendingOperationStore = resolvedPendingOperationStore
        self.localPrivacyPurger = resolvedLocalPrivacyPurger
        self.minimumForegroundSyncInterval = minimumForegroundSyncInterval
        self.failedRunRetryDelay = failedRunRetryDelay
        self.liveSync = liveSync
        self.networkPaths = networkPaths
        // The default streams send files with iOS (`PaeoniaSyncServiceDefaults`).
        self.transfers = transfers ?? (streams.isEmpty ? .shared : nil)
    }

    private static func resolveLocalPrivacyPurger(
        _ localPrivacyPurger: (any LocalPrivacyPurging)?,
        privacyRecordStore: (any LocalPrivacyRecordPurging)?
    ) -> any LocalPrivacyPurging {
        if let localPrivacyPurger {
            return localPrivacyPurger
        }
        if let privacyRecordStore {
            return LocalPrivacyPurgeService(recordStore: privacyRecordStore)
        }
        return NoOpLocalPrivacyPurger()
    }

    private static func makeDefaultStreams(
        accessSnapshotStore: (any AccessSyncSnapshotPersisting)?,
        locationVisibilityStore: (any LocationVisibilitySnapshotPersisting)?,
        ownLocationStore: (any OwnLocationSnapshotPersisting)?,
        memoryStore: (any MemoryRecordPersisting)?,
        pendingOperationHandlers: [any PendingSyncOperationHandling]
    ) -> [any SyncStream] {
        guard let accessSnapshotStore, let locationVisibilityStore, let ownLocationStore, let memoryStore else {
            preconditionFailure("Default sync streams require persistent sync stores")
        }

        return PaeoniaSyncServiceDefaults.makeStreams(
            accessSnapshotStore: accessSnapshotStore,
            locationVisibilityStore: locationVisibilityStore,
            ownLocationStore: ownLocationStore,
            memoryStore: memoryStore,
            pendingOperationHandlers: pendingOperationHandlers
        )
    }

    func configure(session: SyncSession?) {
        guard self.session != session else {
            return
        }

        self.session = session
        sessionGeneration &+= 1
        scheduleGeneration &+= 1
        let transitionGeneration = sessionGeneration
        let transitionScheduleGeneration = scheduleGeneration
        let scheduledRun = scheduledTask
        let runningPipelines = Array(activePipelineTasks.values)

        scheduledRun?.cancel()
        retryTask?.cancel()
        retryTask = nil
        runningPipelines.forEach { $0.cancel() }
        followUpReason = nil
        lastForegroundSyncAt = nil

        guard scheduledRun != nil || !runningPipelines.isEmpty || runLock != .free else {
            scheduledTask = nil
            resumeActiveRunWaiters()
            if hasStarted, session != nil {
                scheduleSync(reason: .startup)
            }
            return
        }

        if runLock != .privacyPurge {
            runLock = .handover
        }
        scheduledTask = Task {
            for pipeline in runningPipelines {
                _ = await pipeline.value
            }
            if let scheduledRun {
                await scheduledRun.value
            }

            finishSessionTransition(
                session: session,
                sessionGeneration: transitionGeneration,
                scheduleGeneration: transitionScheduleGeneration
            )
        }
    }

    /// The root has started this, and the queue follows the connection.
    var isWatching: Bool { connectionTask != nil }

    func start() {
        if transferTasks.isEmpty, let transfers {
            transferTasks = watch(transfers)
        }
        if connectionTask == nil {
            let paths = networkPaths()
            connectionTask = Task { [weak self] in
                var previous: NetworkPathSnapshot?
                for await path in paths {
                    if path.mayHaveReconnected(since: previous) {
                        await self?.connectionCameBack()
                    }
                    previous = path
                }
            }
        }
        guard !hasStarted else {
            return
        }

        hasStarted = true

        if session != nil {
            scheduleSync(reason: .startup)
        }
    }

    func stop() {
        scheduleGeneration &+= 1
        scheduledTask?.cancel()
        scheduledTask = nil
        retryTask?.cancel()
        retryTask = nil
        connectionTask?.cancel()
        connectionTask = nil
        transferTasks.forEach { $0.cancel() }
        transferTasks = []
        activePipelineTasks.values.forEach { $0.cancel() }
        hasStarted = false
        followUpReason = nil
        releaseRunLock()
    }

    /// A cancelled pull may still have a file write in flight. Join every writer and
    /// keep manual runs waiting until new access has been reconciled with local history.
    func prepareHistory(for owner: UUID, _ work: @Sendable () async throws -> Void) async throws {
        guard session == nil || session?.userID == owner else { throw CancellationError() }
        let generation = sessionGeneration
        await quiesceActiveWorkForPrivacyPurge()
        defer { finishPrivacyPurgeQuiescence() }
        try Task.checkCancellation()
        guard generation == sessionGeneration else { throw CancellationError() }
        stop()
        try await work()
    }

    func resetForUserChange() async {
        let oldUserID = session?.userID
        let scheduledRun = scheduledTask
        let runningPipelines = Array(activePipelineTasks.values)
        stop()
        for pipeline in runningPipelines {
            _ = await pipeline.value
        }
        if let scheduledRun {
            await scheduledRun.value
        }
        session = nil
        lastForegroundSyncAt = nil

        if let oldUserID {
            await localPrivacyPurger.purge(
                ownerUserID: oldUserID,
                scope: .departingUser
            )
        }
    }

    @discardableResult
    func purgeRelationshipAccess(
        ownerUserID: UUID,
        permanently: Bool
    ) async -> LocalPrivacyPurgeResult {
        await liveSync?.pause()
        await quiesceActiveWorkForPrivacyPurge()
        let result = await localPrivacyPurger.purge(
            ownerUserID: ownerUserID,
            scope: permanently
                ? .relationshipContentPurged(clearAccessSnapshot: true)
                : .relationshipAccessHidden
        )
        finishPrivacyPurgeQuiescence()
        await liveSync?.resume()
        return result
    }

    @discardableResult
    func retryPendingPrivacyPurges() async -> LocalPrivacyPurgeRetryResult {
        await localPrivacyPurger.retryPendingPurges()
    }

}
