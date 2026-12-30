import Foundation

/// Thrown when the saved payload of a queued write is missing or cannot be read.
/// Sending again cannot fix it, so the drain marks the write failed.
nonisolated struct PendingSyncOperationPayloadError: Error, Equatable, Sendable {}

extension JSONDecoder {
    /// Reads the payload a queued write was saved with. Throws
    /// `PendingSyncOperationPayloadError` when it cannot be read, so the drain
    /// does not retry it forever.
    nonisolated func decodeQueuedPayload<Payload: Decodable>(
        _ type: Payload.Type,
        from data: Data
    ) throws -> Payload {
        do {
            return try decode(type, from: data)
        } catch {
            throw PendingSyncOperationPayloadError()
        }
    }
}

/// A send ran past its limit. It retries like any failed send, but unlike a lost
/// connection it does not stop the run, so the writes behind it still go.
private nonisolated struct OperationDeadlineExceeded: Error {}

/// The person took the write back while it was sending.
private nonisolated struct OperationTakenBack: Error {}

private nonisolated struct OperationSuperseded: Error {}

/// How long a send that uploads files may run: five minutes, or as long as the bytes take at
/// 256 kbit/s, a slow mobile connection. An 80 MB video gets about 44 minutes.
nonisolated enum UploadTimeLimit {
    static let minimum: Duration = .seconds(300)
    static let slowestBytesPerSecond: Int64 = 32_000

    static func forUploading(_ byteCount: Int64) -> Duration {
        max(minimum, .seconds(byteCount / slowestBytesPerSecond))
    }
}

nonisolated enum PendingSyncOperationDrainError: Error, Equatable, Sendable {
    case unsupportedOperationKind(String)
}

nonisolated struct PendingSyncOperationDrainStream: SyncStream {
    /// Asks iOS to keep the app running, and returns what ends that.
    typealias BeginBackgroundTime = @Sendable () async -> @Sendable () async -> Void

    nonisolated let streamKey: SyncStreamKey = .pendingOperations

    private let handlers: [SyncPendingOperationKind: any PendingSyncOperationHandling]
    private let batchSize: Int
    private let retryPolicy: PendingSyncOperationRetryPolicy
    private let operationTimeout: Duration
    private let foregroundStint: @Sendable () async -> Int?
    private let beginBackgroundTime: BeginBackgroundTime
    private let isOffline: @Sendable () async -> Bool
    private let access: PendingSyncAccess?
    private let receiptLookup: OperationReceiptLookup?
    /// Sends files while the app is paused or closed. Without it a send waits for its own files.
    private let transfers: UploadTransfers?
    private let reloadWidgets: @Sendable (SyncPendingOperationKind?) -> Void

    nonisolated init(
        handlers: [any PendingSyncOperationHandling],
        access: PendingSyncAccess? = nil,
        receiptLookup: OperationReceiptLookup? = nil,
        transfers: UploadTransfers? = nil,
        batchSize: Int = 25,
        retryPolicy: PendingSyncOperationRetryPolicy = PendingSyncOperationRetryPolicy(),
        // Photo and voice uploads run inside a send, so this is long, and a handler that
        // uploads more states its own. The sync run has no timeout of its own.
        operationTimeout: Duration = UploadTimeLimit.minimum,
        foregroundStint: @escaping @Sendable () async -> Int? = { @MainActor in AppForeground.stint() },
        beginBackgroundTime: @escaping BeginBackgroundTime = { @MainActor in
            let token = BackgroundTaskToken(name: "Send saved changes")
            return { @MainActor in token.end() }
        },
        isOffline: @escaping @Sendable () async -> Bool = { false },
        reloadWidgets: @escaping @Sendable (SyncPendingOperationKind?) -> Void = LockScreenWidgetReloader
            .reloadIfNotActive(after:)
    ) {
        self.handlers = Dictionary(uniqueKeysWithValues: handlers.map { ($0.operationKind, $0) })
        self.access = access
        self.receiptLookup = receiptLookup
        self.transfers = transfers
        self.batchSize = batchSize
        self.retryPolicy = retryPolicy
        self.operationTimeout = operationTimeout
        self.foregroundStint = foregroundStint
        self.beginBackgroundTime = beginBackgroundTime
        self.isOffline = isOffline
        self.reloadWidgets = reloadWidgets
    }

    nonisolated func scope(for _: SyncSession) -> SyncStreamScope? {
        SyncStreamScope(kind: .user)
    }

    /// Sends ready writes in batches, oldest first within each priority.
    ///
    /// A write that is waiting out its retry delay stays put (`waitsForItsRetry`), and
    /// the retry timer starts a run when the delay ends. Each write is tried at most
    /// once per run. A write that takes longer than its time limit fails like any
    /// other, so the writes behind it still go, and gives up after
    /// `retryPolicy.maximumTimeouts` of them that ran with the app in front the whole
    /// time. When the network is down, the run stops, because every other write would
    /// only wait out its own timeout.
    ///
    /// People send a message and lock the phone at once. iOS would pause the app seconds later,
    /// and the message would wait until they open it again, so sending asks for more time.
    ///
    /// A write whose files are on their way (`UploadTransfers`) lets the ones behind it go first. The end
    /// of the upload starts a new run, which sends it.
    func push(context: SyncContext) async throws {
        // Writes the server accepted still hold what was sent, and nothing reads
        // them again. A failed cleanup must not stop the sending below.
        try? await deleteFinishedWrites(context: context)
        await transfers?.restore()

        var seen = Set<UUID>()
        var held = Set<UUID>()
        defer { transfers?.waiting = held }
        var unsupportedKind: String?
        var isNetworkDown = false
        var endBackgroundTime: (@Sendable () async -> Void)?
        defer {
            if let endBackgroundTime { Task { await endBackgroundTime() } }
        }
        while !isNetworkDown {
            try Task.checkCancellation()
            guard let operations = try await nextBatch(context: context, seen: &seen) else {
                break
            }

            for queued in operations {
                try Task.checkCancellation()
                // One that went before it in this run may have changed it, or ended it.
                guard let operation = try await context.pendingOperationStore.current(queued) else { continue }

                guard let operationKind = operation.operationKind,
                      let handler = handlers[operationKind] else {
                    // This build cannot send it. Keep it, send the writes behind
                    // it, and fail the run afterwards.
                    unsupportedKind = unsupportedKind ?? operation.operationKind?.rawValue ?? "unknown"
                    continue
                }
                if try await mustWait(operation, handler: handler, context: context) {
                    held.insert(operation.operation.id)
                    continue
                }
                if endBackgroundTime == nil { endBackgroundTime = await beginBackgroundTime() }
                isNetworkDown = try await send(operation, with: handler, context: context)
                // One of them may have waited for this write, or its files may have arrived.
                seen.subtract(held)
                held.removeAll()
                if isNetworkDown {
                    break
                }
            }
        }

        if let unsupportedKind {
            throw PendingSyncOperationDrainError.unsupportedOperationKind(unsupportedKind)
        }
    }
}

nonisolated extension PendingSyncOperationDrainStream {
    /// The next writes that may go now, or nil when this run has seen them all.
    private func nextBatch(
        context: SyncContext, seen: inout Set<UUID>
    ) async throws -> [PendingSyncOperationSnapshot]? {
        let now = Date()
        let operations = try await context.pendingOperationStore.nextReadyBatch(
            ownerUserID: context.session.userID, reason: context.reason, now: now, batchSize: batchSize,
            excluding: seen
        )
        guard !operations.isEmpty else { return nil }
        seen.formUnion(operations.lazy.map(\.operation.id))
        return operations.filter { !$0.waitsForItsRetry(in: context.reason, at: now) }
    }

    /// Sends one write and records how it went. Returns true when it failed
    /// because the network is down.
    private func send(
        _ operation: PendingSyncOperationSnapshot,
        with handler: any PendingSyncOperationHandling,
        context: SyncContext
    ) async throws -> Bool {
        let store = context.pendingOperationStore
        let operationID = operation.operation.id
        guard operation.ownerUserID == context.session.userID else { return false }

        let identity: EncryptionIdentity?
        do {
            identity = try access?.authorize(operation, in: context.session)
        } catch is PendingSyncOperationPayloadError {
            try await recordUnreadable(operation, handler: handler, context: context)
            return false
        } catch where PendingSyncAccess.waitsForAccess(error) {
            try await store.waitForAccess(
                operation, afterSending: operation.lastFailureKind == .interrupted, policy: retryPolicy
            )
            return false
        }
        if operation.staysUntriedOffline, await isOffline() {
            try await recordRetryOrTerminalFailure(
                operation: operation, attemptNumber: 1, failure: PendingSyncFailure(URLError(.notConnectedToInternet)),
                nextRetryAt: nil, mayGiveUp: false, handler: handler, context: context
            )
            return true
        }
        try Task.checkCancellation()
        do {
            try await store.markSending(clientOperationID: operationID, at: Date())
        } catch PendingSyncOperationClaimError.notPending {
            return false
        }
        let errand = handler.sendsFilesInBackground
            ? transfers.map { UploadTransfers.Errand($0, owner: operation.ownerUserID, operation: operationID) } : nil
        return try await ContentRetryBatch.$current.withValue(ContentRetryBatch(operation: operationID)) {
            try await PaeoniaEncryption.$pendingIdentity.withValue(identity) {
                try await UploadErrands.$current.withValue(errand) {
                    try await sendClaimed(operation, handler: handler, identity: identity, context: context)
                }
            }
        }
    }

    /// True behind an earlier write, and until the write's own files have arrived. One that the person took back
    /// stops its files and goes on at once.
    private func mustWait(
        _ operation: PendingSyncOperationSnapshot, handler: any PendingSyncOperationHandling, context: SyncContext
    ) async throws -> Bool {
        let id = operation.operation.id
        if let transfers, transfers.isUnderway(id) {
            if await handler.isTakenBack(operation, context: context) {
                await transfers.cancel([id])
                return false
            }
            if let needed = await handler.neededFiles(of: operation, context: context) {
                await transfers.stop(id, besides: needed)
            }
            if transfers.isUnderway(id), !operation.wasInterrupted { return true }
        }
        guard try await handler.waitsForEarlierWrite(operation, context: context) else { return false }
        // Its files may start while it waits, so iOS has them before the app closes.
        return !(handler.startsFilesEarly(operation) && transfers?.hasRoom(owner: operation.ownerUserID) == true)
    }

    /// One try. Files that are on their way are no failure, and the write only waits for them.
    private func attempt(
        _ operation: PendingSyncOperationSnapshot, handler: any PendingSyncOperationHandling,
        identity: EncryptionIdentity?, context: SyncContext
    ) async throws {
        do {
            let result = try await sendWithinLimit(
                operation, with: handler, context: context,
                within: handler.timeLimit(for: operation) ?? operationTimeout
            )
            try await finish(result, for: operation, handler: handler, identity: identity, context: context)
        } catch is UploadUnderway {
            try await context.pendingOperationStore.markRetryableFailure(
                clientOperationID: operation.operation.id, failure: .uploading(after: operation),
                nextRetryAt: nil, at: Date()
            )
        }
    }

    private func sendClaimed(
        _ operation: PendingSyncOperationSnapshot,
        handler: any PendingSyncOperationHandling,
        identity: EncryptionIdentity?,
        context: SyncContext
    ) async throws -> Bool {
        let store = context.pendingOperationStore
        let stint = await foregroundStint()
        do {
            try await attempt(operation, handler: handler, identity: identity, context: context)
        } catch is OperationSuperseded {
            return false
        } catch where Task.isCancelled || error is CancellationError {
            try await store.waitForAccess(operation, afterSending: true, policy: retryPolicy)
            throw CancellationError()
        } catch is SubscriptionEnded {
            // The server took nothing of this try, so a write that was new still is.
            try await store.waitForAccess(
                operation, afterSending: operation.hasBeenAttempted, subscriptionEnded: true, policy: retryPolicy
            )
        } catch where PendingSyncAccess.waitsForAccess(error) || (try? access?.identify()) != identity {
            try await store.waitForAccess(operation, afterSending: true, policy: retryPolicy)
        } catch is DeliveryUnconfirmed {
            try await recoverUnconfirmed(
                operation, handler: handler, context: context, message: "Delivery confirmation expired"
            )
        } catch is OperationTakenBack {
            // The next try only finds out whether the server has it, so it may go at once.
            try await store.markRetryableFailure(
                clientOperationID: operation.operation.id,
                failure: .retryLater,
                nextRetryAt: Date(),
                at: Date()
            )
        } catch {
            guard try await store.isSending(operation) else { return false }
            try await recordFailedTry(error, of: operation, startedIn: stint, handler: handler, context: context)
            return Self.isNetworkDown(error)
        }
        return false
    }

    private func finish(
        _ result: PendingSyncOperationSendResult, for operation: PendingSyncOperationSnapshot,
        handler: any PendingSyncOperationHandling, identity: EncryptionIdentity?, context: SyncContext
    ) async throws {
        guard try await context.pendingOperationStore.isSending(operation) else { return }
        try Task.checkCancellation()
        try access?.validate(identity)
        try await record(result, for: operation, handler: handler, context: context)
        switch result {
        // The next try repeats what this one sealed. The person can ask for one after a refusal.
        case .retry, .refused: return
        case .succeeded, .terminalFailure:
            ContentRetryBatch.current?.finish()
            transfers?.release(operation.operation.id)
        }
    }

    private func recoverUnconfirmed(
        _ operation: PendingSyncOperationSnapshot, handler: any PendingSyncOperationHandling,
        context: SyncContext, message: String, isUnsent: Bool = false
    ) async throws {
        let store = context.pendingOperationStore
        guard try await store.isSending(operation) else { return }
        let id = operation.operation.id
        guard !Task.isCancelled, let identity = PaeoniaEncryption.pendingIdentity,
              (try? access?.authorize(operation, in: context.session)) == identity else {
            try await store.waitForAccess(operation, afterSending: true, policy: retryPolicy)
            return
        }
        let recovered = if isUnsent {
            await handler.recoverUnsent(operation, context: context)
        } else {
            await handler.recoverUnconfirmed(operation, context: context)
        }
        guard try await store.isSending(operation) else { return }
        guard !Task.isCancelled, (try? access?.identify()) == identity else {
            try await store.waitForAccess(operation, afterSending: true, policy: retryPolicy)
            return
        }
        if recovered {
            try await store.markTerminalFailure(clientOperationID: id, errorDescription: message, at: Date())
        } else {
            try await store.markUnconfirmed(clientOperationID: id, at: Date())
        }
        ContentRetryBatch.current?.finish()
    }

    private func recordUnreadable(
        _ operation: PendingSyncOperationSnapshot, handler: any PendingSyncOperationHandling, context: SyncContext
    ) async throws {
        try Task.checkCancellation()
        await handler.gaveUp(on: operation, context: context)
        try await context.pendingOperationStore.markTerminalFailure(
            clientOperationID: operation.operation.id, errorDescription: "The saved data could not be read", at: Date()
        )
    }

    private func recordFailedTry(
        _ error: any Error,
        of operation: PendingSyncOperationSnapshot,
        startedIn stint: Int?,
        handler: any PendingSyncOperationHandling,
        context: SyncContext
    ) async throws {
        if error is PendingSyncOperationPayloadError {
            try await recordUnreadable(operation, handler: handler, context: context)
            return
        }
        if try await recordedTooManyRequests(error, of: operation, handler: handler, context: context) { return }
        // iOS sent the file for as long as it could, whether the app was open or not.
        let cut = error as? UploadCutShort
        let wasCutShort = cut != nil
        let timedOut = error is OperationDeadlineExceeded || wasCutShort
        // The time limit's clock runs on while iOS pauses the app in the background, so a
        // try the person left the app during may have had little time to send.
        let stintNow = await foregroundStint()
        let timedOutInFront = wasCutShort || (timedOut && stint != nil && stintNow == stint)
        // iOS drops the connection of an app it pauses, which says nothing about the network. So the
        // write goes again at once, not up to a minute after the person is back.
        let wasCutOff = stintNow != stint && Self.isNetworkDown(error)
        var failure = error is OperationDeadlineExceeded
            ? PendingSyncFailure(kind: .noAnswer, description: error.logDescription) : PendingSyncFailure(error)
        failure.timedOut = timedOutInFront
        try await recordRetryOrTerminalFailure(
            operation: operation,
            attemptNumber: operation.attemptCount + 1,
            failure: failure,
            nextRetryAt: wasCutOff ? Date() : nil,
            // A write that waits for a connection is safe on the phone, however long it waits.
            // A send that keeps running out of time with the app in front on a working
            // connection will not get through, so it gives up after a few tries and shows
            // as not sent.
            mayGiveUp: timedOut
                ? timedOutInFront
                    && (cut?.isLast == true || retryPolicy.hasTimedOutTooOften(operation.timedOutAttempts + 1))
                : failure.kind != .offline && !Self.isNetworkDown(error) && !Self.isWeakConnection(error),
            ignoresAge: timedOut,
            handler: handler,
            context: context
        )
    }

    private func record(
        _ result: PendingSyncOperationSendResult,
        for operation: PendingSyncOperationSnapshot,
        handler: any PendingSyncOperationHandling,
        context: SyncContext
    ) async throws {
        let store = context.pendingOperationStore
        switch result {
        case .succeeded:
            try await store.markSucceeded(clientOperationID: operation.operation.id, at: Date())
            await handler.didRecordSuccess(of: operation)
            // The server has the change, so the Lock Screen widgets can fetch it.
            reloadWidgets(operation.operationKind)
        case let .retry(nextRetryAt):
            try await recordRetryOrTerminalFailure(
                operation: operation,
                attemptNumber: operation.attemptCount + 1,
                failure: .retryLater,
                nextRetryAt: nextRetryAt,
                handler: handler,
                context: context
            )
        case let .refused(errorDescription):
            try await store.markRefused(
                clientOperationID: operation.operation.id, errorDescription: errorDescription, at: Date()
            )
            reloadWidgets(operation.operationKind)
        case let .terminalFailure(errorDescription):
            try await store.markTerminalFailure(
                clientOperationID: operation.operation.id,
                errorDescription: errorDescription,
                at: Date()
            )
            // The widgets show a change that waits, so a refused one must leave them.
            reloadWidgets(operation.operationKind)
        }
    }
}

nonisolated extension PendingSyncOperationDrainStream {
    /// Cancels the send once `limit` passes and throws `OperationDeadlineExceeded`, or
    /// once the person takes it back and throws `OperationTakenBack`.
    private nonisolated func sendWithinLimit(
        _ operation: PendingSyncOperationSnapshot,
        with handler: any PendingSyncOperationHandling,
        context: SyncContext,
        within limit: Duration
    ) async throws -> PendingSyncOperationSendResult {
        // Listens before asking, so a take-back between the two is not missed.
        let changes = LocalStoreChanges.changes(in: .pendingOperations)
        let wasTakenBack = await handler.isTakenBack(operation, context: context)
        guard try await context.pendingOperationStore.isSending(operation) else { throw OperationSuperseded() }
        return try await withThrowingTaskGroup(of: PendingSyncOperationSendResult.self) { group in
            group.addTask {
                try Task.checkCancellation()
                try access?.validate(PaeoniaEncryption.pendingIdentity)
                return try await handler.sendRecoveringRotation(
                    operation, context: context, access: access, lookup: receiptLookup
                )
            }
            group.addTask {
                // Runs on while iOS pauses the app in the background, so `recordFailedTry`
                // counts a timeout toward giving up only when the app stayed in front.
                try await Task.sleep(for: limit, clock: .suspending)
                throw OperationDeadlineExceeded()
            }
            // A send that starts taken back makes no new upload, so it runs to its end.
            if !wasTakenBack {
                group.addTask {
                    for await change in changes where change.ownerUserID == operation.ownerUserID {
                        guard try await context.pendingOperationStore.isSending(operation) else {
                            throw OperationSuperseded()
                        }
                        if await handler.isTakenBack(operation, context: context) { throw OperationTakenBack() }
                    }
                    throw CancellationError()
                }
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else {
                throw OperationDeadlineExceeded()
            }
            return result
        }
    }

    /// Failures a better connection fixes, without the network being down.
    private nonisolated static func isWeakConnection(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else { return false }
        switch urlError.code {
        case .cannotFindHost, .dnsLookupFailed, .dataNotAllowed, .internationalRoamingOff:
            return true
        default:
            return false
        }
    }

    private nonisolated static func isNetworkDown(_ error: any Error) -> Bool {
        guard let urlError = error as? URLError else {
            return false
        }
        switch urlError.code {
        case .notConnectedToInternet, .timedOut, .cannotConnectToHost, .networkConnectionLost:
            return true
        default:
            return false
        }
    }

    // swiftlint:disable:next function_parameter_count
    private func recordRetryOrTerminalFailure(
        operation: PendingSyncOperationSnapshot,
        attemptNumber: Int,
        failure: PendingSyncFailure,
        nextRetryAt: Date?,
        mayGiveUp: Bool = true,
        ignoresAge: Bool = false,
        handler: any PendingSyncOperationHandling,
        context: SyncContext
    ) async throws {
        let now = Date()
        // Nobody sees a write that the person took back, so there is nothing to show when it gives up.
        if mayGiveUp, handler.showsGivenUpWrites, ignoresAge || retryPolicy.shouldMarkTerminal(
            attemptNumber: attemptNumber,
            createdAt: operation.operation.localCreatedAt,
            now: now
        ), try await !handler.onlyDeletes(operation, context: context) {
            if access != nil {
                return try await recoverUnconfirmed(
                    operation, handler: handler, context: context, message: failure.description,
                    isUnsent: failure.kind == .cutShort
                )
            }
            await handler.gaveUp(on: operation, context: context)
            try await context.pendingOperationStore.markTerminalFailure(
                clientOperationID: operation.operation.id,
                errorDescription: failure.description,
                at: now
            )
            return
        }

        try await context.pendingOperationStore.markRetryableFailure(
            clientOperationID: operation.operation.id,
            failure: failure,
            nextRetryAt: nextRetryAt ?? retryPolicy.nextRetryDate(
                attemptNumber: attemptNumber,
                now: now,
                failure: failure.kind
            ),
            at: now
        )
    }
}

nonisolated extension PendingSyncOperationDrainStream {
    private func deleteFinishedWrites(context: SyncContext) async throws {
        for handler in handlers.values { try await handler.rescueFinishedWrites(context: context) }
        try await context.pendingOperationStore.deleteCompleted(ownerUserID: context.session.userID)
    }

    /// True when the server refused because this person sent too much at once. Nothing is
    /// wrong with the write, so it never gives up. It waits at least its full delay, because
    /// trying sooner spends the account's budget again.
    private func recordedTooManyRequests(
        _ error: any Error,
        of operation: PendingSyncOperationSnapshot,
        handler: any PendingSyncOperationHandling,
        context: SyncContext
    ) async throws -> Bool {
        guard case .server(code: PaeoniaConvexError.tooManyRequestsCode, _)? = error as? PaeoniaConvexError else {
            return false
        }
        let attemptNumber = operation.attemptCount + 1
        try await recordRetryOrTerminalFailure(
            operation: operation,
            attemptNumber: attemptNumber,
            failure: .tooManyRequests,
            nextRetryAt: retryPolicy.nextRateLimitRetryDate(attemptNumber: attemptNumber, now: Date()),
            mayGiveUp: false,
            handler: handler,
            context: context
        )
        return true
    }
}
