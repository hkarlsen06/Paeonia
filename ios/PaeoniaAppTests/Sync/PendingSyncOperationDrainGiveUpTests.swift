import Foundation
import Testing
@testable import PaeoniaApp

/// Phones that failed together do not all try again at the same moment.
struct PendingSyncOperationRetryPolicyTests {
    @Test func anOrdinaryRetryWaitsBetweenHalfAndAllOfItsDelay() {
        let policy = PendingSyncOperationRetryPolicy()
        let now = Date()
        for _ in 0..<100 {
            #expect((1.5...3).contains(policy.nextRetryDate(attemptNumber: 1, now: now).timeIntervalSince(now)))
            #expect((60...120).contains(policy.nextRetryDate(attemptNumber: 9, now: now).timeIntervalSince(now)))
        }
    }
}

/// What the drain does with a write that keeps failing, and with a connection that is down.
struct PendingSyncOperationDrainGiveUpTests {
    private let owner = UUID()

    @Test func anOldWriteGivesUpAfterEnoughFailuresAndTellsItsHandler() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let old = try await enqueue(1, createdAt: Date().addingTimeInterval(-3 * 24 * 3_600), in: store)
        let handler = ScriptedHandler(failure: ScriptedFailure.serverError)
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler],
            retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 0)
        )

        for _ in 0..<4 {
            try await stream.push(context: context(store))
        }

        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.isEmpty)
        #expect(await handler.gaveUpIDs == [old.id])
    }

    @Test func aWriteWhoseHandlerCannotShowTheFailureNeverGivesUp() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        _ = try await enqueue(1, createdAt: Date().addingTimeInterval(-3 * 24 * 3_600), in: store)
        let handler = ScriptedHandler(failure: ScriptedFailure.serverError, showsGivenUpWrites: false)
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler],
            retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 0)
        )

        for _ in 0..<6 {
            try await stream.push(context: context(store))
        }

        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.first?.status == .failedRetryable)
        #expect(await handler.gaveUpIDs.isEmpty)
    }

    @Test func anOldWriteKeepsItsFirstTriesBeforeGivingUp() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        _ = try await enqueue(1, createdAt: Date().addingTimeInterval(-3 * 24 * 3_600), in: store)
        let handler = ScriptedHandler(failure: ScriptedFailure.serverError)
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler],
            retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 0)
        )

        for _ in 0..<3 {
            try await stream.push(context: context(store))
        }

        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.count == 1)
        #expect(await handler.gaveUpIDs.isEmpty)
    }

    @Test func aWriteWaitingForAConnectionNeverGivesUp() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        _ = try await enqueue(1, createdAt: Date().addingTimeInterval(-30 * 24 * 3_600), in: store)
        let handler = ScriptedHandler(failure: URLError(.notConnectedToInternet))
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler],
            retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 0)
        )

        for _ in 0..<6 {
            try await stream.push(context: context(store))
        }

        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.first?.status == .failedRetryable)
        #expect(await handler.gaveUpIDs.isEmpty)
    }

    @Test func anOldWriteTheServerSaysCameTooFastNeverGivesUp() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        _ = try await enqueue(1, createdAt: Date().addingTimeInterval(-3 * 24 * 3_600), in: store)
        let handler = ScriptedHandler(failure: Self.tooManyRequests)
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler],
            retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 0)
        )

        for _ in 0..<6 {
            try await stream.push(context: context(store))
        }

        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.first?.status == .failedRetryable)
        #expect(await handler.sentIDs.count == 6)
        #expect(await handler.gaveUpIDs.isEmpty)
    }

    @Test func aWriteTheServerSaysCameTooFastWaitsAtLeastItsWholeDelay() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        _ = try await enqueue(1, createdAt: Date(), in: store)
        let handler = ScriptedHandler(failure: Self.tooManyRequests)
        let stream = PendingSyncOperationDrainStream(handlers: [handler])
        let start = Date()

        try await stream.push(context: context(store))

        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        let wait = try #require(inFlight.first?.nextRetryAt).timeIntervalSince(start)
        #expect((60...91).contains(wait))
    }

    private static let tooManyRequests = PaeoniaConvexError.server(
        code: PaeoniaConvexError.tooManyRequestsCode, message: "too many requests: anyMutation"
    )

    @Test func aPayloadThatCannotBeReadFailsForGoodInsteadOfRetrying() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        _ = try await enqueue(1, createdAt: Date(), in: store)
        let handler = ScriptedHandler(failure: PendingSyncOperationPayloadError())
        let stream = PendingSyncOperationDrainStream(handlers: [handler])

        try await stream.push(context: context(store))

        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.isEmpty)
        #expect(await handler.sentIDs.count == 1)
    }

    @Test func queuedPayloadDecodingTurnsAnyDecodeFailureIntoAPayloadError() {
        #expect(throws: PendingSyncOperationPayloadError()) {
            try JSONDecoder().decodeQueuedPayload([String].self, from: Data("{".utf8))
        }
        #expect(throws: PendingSyncOperationPayloadError()) {
            try JSONDecoder().decodeQueuedPayload([String].self, from: Data("{\"a\":1}".utf8))
        }
    }

    @Test func aLostConnectionStopsTheRunInsteadOfTryingEveryWrite() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let first = try await enqueue(1, createdAt: Date(), in: store)
        _ = try await enqueue(2, createdAt: Date(), in: store)
        _ = try await enqueue(3, createdAt: Date(), in: store)
        let handler = ScriptedHandler(failure: URLError(.notConnectedToInternet))
        let stream = PendingSyncOperationDrainStream(handlers: [handler])

        try await stream.push(context: context(store))

        #expect(await handler.sentIDs == [first.id])
        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.count == 3)
        #expect(inFlight.first?.status == .failedRetryable)
    }

    @Test func aServerErrorDoesNotStopTheRun() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        _ = try await enqueue(1, createdAt: Date(), in: store)
        _ = try await enqueue(2, createdAt: Date(), in: store)
        let handler = ScriptedHandler(failure: ScriptedFailure.serverError)
        let stream = PendingSyncOperationDrainStream(handlers: [handler])

        try await stream.push(context: context(store))

        #expect(await handler.sentIDs.count == 2)
    }

    @Test func aSlowWriteFailsAfterItsOwnLimitAndTheWritesBehindItStillGo() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let slow = try await enqueue(1, createdAt: Date(), in: store)
        let fast = try await enqueue(2, createdAt: Date(), in: store)
        let handler = ScriptedHandler(sleepingOn: slow.id)
        let stream = PendingSyncOperationDrainStream(handlers: [handler], operationTimeout: .milliseconds(50))

        try await stream.push(context: context(store))

        #expect(await handler.sentIDs == [slow.id, fast.id])
        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.map(\.operation.id) == [slow.id])
        #expect(inFlight.first?.status == .failedRetryable)
    }

    @Test func aWriteThatKeepsRunningOutOfTimeGivesUpAfterThreeTriesWhateverItsAge() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let slow = try await enqueue(1, createdAt: Date(), in: store)
        let handler = ScriptedHandler(sleepingOn: slow.id)
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler],
            retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 0),
            operationTimeout: .milliseconds(50),
            foregroundStint: { 0 }
        )

        for _ in 0..<2 {
            try await stream.push(context: context(store))
        }
        #expect(try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer).count == 1)
        #expect(await handler.gaveUpIDs.isEmpty)

        try await stream.push(context: context(store))

        #expect(try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer).isEmpty)
        #expect(await handler.gaveUpIDs == [slow.id])
    }

    @Test func aWriteThatRunsOutOfTimeWhileThePersonLeftTheAppNeverGivesUp() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let slow = try await enqueue(1, createdAt: Date(), in: store)
        let handler = ScriptedHandler(sleepingOn: slow.id)
        let leaves = LeaveCounter()
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler],
            retryPolicy: PendingSyncOperationRetryPolicy(baseDelaySeconds: 0),
            operationTimeout: .milliseconds(50),
            foregroundStint: { await leaves.next() }
        )

        for _ in 0..<5 {
            try await stream.push(context: context(store))
        }

        #expect(await handler.sentIDs == Array(repeating: slow.id, count: 5))
        let inFlight = try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer)
        #expect(inFlight.first?.status == .failedRetryable)
        #expect(await handler.gaveUpIDs.isEmpty)
    }

    /// Locking the phone mid-send breaks the connection. That says nothing about the network, so
    /// the write must not wait up to a minute after the person is back, when they may leave again.
    @Test(arguments: [[1, 2], [1, nil], [nil, 2]] as [[Int?]])
    func aWriteCutOffWhileThePersonLeftTheAppGoesAgainRightAway(stints: [Int?]) async throws {
        let store = InMemoryPendingSyncOperationRepository()
        _ = try await enqueue(1, createdAt: Date(), in: store)
        let script = StintScript(stints)
        let stream = PendingSyncOperationDrainStream(
            handlers: [ScriptedHandler(failure: URLError(.networkConnectionLost))],
            foregroundStint: { await script.next() }
        )
        let start = Date()

        try await stream.push(context: context(store))

        let next = try #require(try await store.nextPendingOperationDate(ownerUserID: owner, now: start))
        #expect(next.timeIntervalSince(start) < 5)
    }

    @Test(arguments: [[1, 1], [nil, nil]] as [[Int?]])
    func aLostConnectionWhileThePersonStayedOrWasAwayWaitsForItsRetry(stints: [Int?]) async throws {
        let store = InMemoryPendingSyncOperationRepository()
        _ = try await enqueue(1, createdAt: Date(), in: store)
        let script = StintScript(stints)
        let stream = PendingSyncOperationDrainStream(
            handlers: [ScriptedHandler(failure: URLError(.networkConnectionLost))],
            foregroundStint: { await script.next() }
        )
        let start = Date()

        try await stream.push(context: context(store))

        let next = try #require(try await store.nextPendingOperationDate(ownerUserID: owner, now: start))
        #expect(next.timeIntervalSince(start) > 20)
    }

    @Test func aRunAsksForBackgroundTimeOnlyWhileItSends() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let time = BackgroundTimeRecorder()
        let stream = PendingSyncOperationDrainStream(
            handlers: [BackgroundTimeHandler(time: time)],
            beginBackgroundTime: {
                await time.begin()
                return { await time.end() }
            }
        )
        try await stream.push(context: context(store))
        #expect(await time.begins == 0)

        _ = try await enqueue(1, createdAt: Date(), in: store)
        _ = try await enqueue(2, createdAt: Date(), in: store)
        try await stream.push(context: context(store))
        #expect(await time.heldDuringSends == [true, true])
        #expect(await time.begins == 1)
        for _ in 0..<200 where await time.isHeld { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await !time.isHeld)
    }

    @Test func aWriteThatStatesALongerLimitIsNotCutOffByTheDrainsLimit() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let upload = try await enqueue(1, createdAt: Date(), in: store)
        let handler = ScriptedHandler(sleepingOn: upload.id, for: .milliseconds(200), timeLimit: .seconds(10))
        let stream = PendingSyncOperationDrainStream(handlers: [handler], operationTimeout: .milliseconds(50))

        try await stream.push(context: context(store))

        #expect(try await store.inFlightOperations(ownerUserID: owner, kind: .submitDailyAnswer).isEmpty)
        #expect(await handler.gaveUpIDs.isEmpty)
    }

    @Test func aFailedWriteIsNotSentAgainBeforeItsRetryDate() async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let waiting = try await enqueue(1, createdAt: Date(), in: store)
        let handler = ScriptedHandler(failure: ScriptedFailure.serverError)
        let stream = PendingSyncOperationDrainStream(handlers: [handler])

        try await stream.push(context: context(store))
        try await stream.push(context: context(store))

        // The first run set a retry date a minute out, so the second run left it alone.
        #expect(await handler.sentIDs == [waiting.id])
    }

    /// The developer's iPad sent a chat message offline, and it still showed as sending
    /// about 90 seconds after the connection came back, until its retry date.
    @Test(arguments: [SyncRequestReason.startup, .foreground, .reconnected])
    func aWriteThatFailedOfflineGoesWhenTheConnectionMayBeBack(reason: SyncRequestReason) async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let waiting = try await enqueue(1, createdAt: Date(), in: store)
        let handler = ScriptedHandler(failure: URLError(.notConnectedToInternet))
        let stream = PendingSyncOperationDrainStream(handlers: [handler])

        try await stream.push(context: context(store))
        // A run for a new write leaves it to its retry date.
        try await stream.push(context: context(store))
        try await stream.push(context: context(store, reason: reason))

        #expect(await handler.sentIDs == [waiting.id, waiting.id])
    }

    @Test(arguments: [SyncRequestReason.startup, .foreground, .reconnected])
    func aWriteThatFailedOnTheServerWaitsForItsRetryDate(reason: SyncRequestReason) async throws {
        let store = InMemoryPendingSyncOperationRepository()
        let waiting = try await enqueue(1, createdAt: Date(), in: store)
        let handler = ScriptedHandler(failure: ScriptedFailure.serverError)
        let stream = PendingSyncOperationDrainStream(handlers: [handler])

        try await stream.push(context: context(store))
        try await stream.push(context: context(store, reason: reason))

        #expect(await handler.sentIDs == [waiting.id])
    }

    private func context(
        _ store: any PendingSyncOperationPersisting,
        reason: SyncRequestReason = .localChange
    ) -> SyncContext {
        SyncContext(
            session: SyncSession(userID: owner),
            reason: reason,
            pendingOperationStore: store
        )
    }

    private func enqueue(
        _ sequence: Int,
        createdAt: Date,
        in store: any PendingSyncOperationPersisting
    ) async throws -> SyncClientOperation {
        let operation = SyncClientOperation(
            clientID: UUID(),
            clientSequence: Int64(sequence),
            localCreatedAt: createdAt.addingTimeInterval(TimeInterval(sequence))
        )
        try await store.enqueue(
            PendingSyncOperationRequest(
                ownerUserID: owner,
                operation: operation,
                operationKind: .submitDailyAnswer,
                idempotencyScope: "test:\(operation.id)"
            )
        )
        return operation
    }
}

private actor BackgroundTimeRecorder {
    private(set) var begins = 0
    private(set) var isHeld = false
    private(set) var heldDuringSends: [Bool] = []

    func begin() {
        begins += 1
        isHeld = true
    }

    func end() { isHeld = false }
    func noteSend() { heldDuringSends.append(isHeld) }
}

private struct BackgroundTimeHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .submitDailyAnswer
    let time: BackgroundTimeRecorder

    func send(
        _: PendingSyncOperationSnapshot, context _: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        await time.noteSend()
        return .succeeded
    }
}

/// An app the person leaves during every try, so each reading differs from the last.
/// What each read of the foreground stint gives. The last one repeats.
private actor StintScript {
    private var stints: [Int?]

    init(_ stints: [Int?]) { self.stints = stints }

    func next() -> Int? { stints.count > 1 ? stints.removeFirst() : stints[0] }
}

private actor LeaveCounter {
    private var leaves = 0

    func next() -> Int? {
        leaves += 1
        return leaves
    }
}

private enum ScriptedFailure: Error {
    case serverError
}

/// Fails every send with `failure`, except a write it is told to leave hanging.
private actor ScriptedHandler: PendingSyncOperationHandling {
    nonisolated let operationKind: SyncPendingOperationKind = .submitDailyAnswer
    nonisolated let showsGivenUpWrites: Bool
    private let failure: (any Error)?
    private let sleepingID: UUID?
    private let sleepDuration: Duration
    private nonisolated let statedTimeLimit: Duration?
    private(set) var sentIDs: [UUID] = []
    private(set) var gaveUpIDs: [UUID] = []

    init(failure: any Error, showsGivenUpWrites: Bool = true) {
        self.failure = failure
        self.showsGivenUpWrites = showsGivenUpWrites
        sleepingID = nil
        sleepDuration = .zero
        statedTimeLimit = nil
    }

    init(sleepingOn sleepingID: UUID, for sleep: Duration = .seconds(60), timeLimit: Duration? = nil) {
        failure = nil
        showsGivenUpWrites = true
        self.sleepingID = sleepingID
        sleepDuration = sleep
        statedTimeLimit = timeLimit
    }

    nonisolated func timeLimit(for _: PendingSyncOperationSnapshot) -> Duration? {
        statedTimeLimit
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context _: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        sentIDs.append(operation.operation.id)
        if operation.operation.id == sleepingID {
            try await Task.sleep(for: sleepDuration)
        }
        if let failure {
            throw failure
        }
        return .succeeded
    }

    func gaveUp(on operation: PendingSyncOperationSnapshot, context _: SyncContext) {
        gaveUpIDs.append(operation.operation.id)
    }
}
