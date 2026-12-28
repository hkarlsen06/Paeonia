import Foundation
@testable import PaeoniaApp

struct SyncPrivacyPurgeCall: Equatable, Sendable {
    let ownerUserID: UUID
    let scope: LocalPrivacyPurgeScope
}

actor RecordingSyncPrivacyPurger {
    private(set) var calls: [SyncPrivacyPurgeCall] = []

    func purge(
        ownerUserID: UUID,
        scope: LocalPrivacyPurgeScope
    ) -> LocalPrivacyPurgeResult {
        calls.append(SyncPrivacyPurgeCall(ownerUserID: ownerUserID, scope: scope))
        return .completed
    }
}

extension RecordingSyncPrivacyPurger: LocalPrivacyPurging {}

/// Holds every purge until the test releases it.
actor BlockingSyncPrivacyPurger {
    private var hasStarted = false
    private var startWaiters: [CheckedContinuation<Void, Never>] = []
    private var release: CheckedContinuation<Void, Never>?

    func purge(
        ownerUserID _: UUID,
        scope _: LocalPrivacyPurgeScope
    ) async -> LocalPrivacyPurgeResult {
        hasStarted = true
        startWaiters.forEach { $0.resume() }
        startWaiters.removeAll()
        await withCheckedContinuation { release = $0 }
        return .completed
    }

    func waitForPurgeToStart() async {
        guard !hasStarted else { return }
        await withCheckedContinuation { startWaiters.append($0) }
    }

    func releasePurge() {
        release?.resume()
        release = nil
    }
}

extension BlockingSyncPrivacyPurger: LocalPrivacyPurging {}

actor AsyncCompletionProbe {
    private var completed = false

    var isCompleted: Bool {
        completed
    }

    func markCompleted() {
        completed = true
    }
}

enum RecordingSyncStreamError: Error {
    case requestedFailure
}

actor BlockingFirstPushSyncStream {
    nonisolated let streamKey: SyncStreamKey
    private var recordedEvents: [String] = []
    private var firstPushStarted = false
    private var firstPushStartedContinuation: CheckedContinuation<Void, Never>?
    private var firstPushReleaseContinuation: CheckedContinuation<Void, Never>?
    private var recordedCoupleIDs: [UUID?] = []
    private var cancellationCount = 0
    private var cancellationWaiters: [CheckedContinuation<Void, Never>] = []
    private var pushCountWaiters: [CheckedContinuation<Void, Never>] = []

    init(streamKey: SyncStreamKey) {
        self.streamKey = streamKey
    }

    nonisolated func scope(for _: SyncSession) -> SyncStreamScope? {
        SyncStreamScope(kind: .user)
    }

    var events: [String] {
        recordedEvents
    }

    var pushedCoupleIDs: [UUID?] {
        recordedCoupleIDs
    }

    var pushCount: Int {
        recordedCoupleIDs.count
    }

    func waitForFirstPush() async {
        if firstPushStarted {
            return
        }

        await withCheckedContinuation { continuation in
            firstPushStartedContinuation = continuation
        }
    }

    func releaseFirstPush() {
        firstPushReleaseContinuation?.resume()
        firstPushReleaseContinuation = nil
    }

    func waitForCancellationCount(_ expectedCount: Int) async {
        if cancellationCount >= expectedCount {
            return
        }

        await withCheckedContinuation { continuation in
            cancellationWaiters.append(continuation)
        }
    }

    func waitForPushCount(_ expectedCount: Int) async {
        if recordedCoupleIDs.count >= expectedCount {
            return
        }

        await withCheckedContinuation { continuation in
            pushCountWaiters.append(continuation)
        }
    }

    private func recordCancellation() {
        cancellationCount += 1
        cancellationWaiters.forEach { $0.resume() }
        cancellationWaiters.removeAll()
    }

    func push(context: SyncContext) async {
        recordedEvents.append("\(streamKey.rawValue).push.\(context.reason.rawValue)")
        recordedCoupleIDs.append(context.session.activeCoupleID)
        pushCountWaiters.forEach { $0.resume() }
        pushCountWaiters.removeAll()

        if !firstPushStarted {
            firstPushStarted = true
            firstPushStartedContinuation?.resume()
            firstPushStartedContinuation = nil

            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    firstPushReleaseContinuation = continuation
                }
            } onCancel: {
                Task { await self.recordCancellation() }
            }
        }
    }
}

extension BlockingFirstPushSyncStream: SyncStream {}

actor FailOnceSyncStream {
    nonisolated let streamKey: SyncStreamKey
    private var recordedEvents: [String] = []
    private var pushCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(streamKey: SyncStreamKey) {
        self.streamKey = streamKey
    }

    nonisolated func scope(for _: SyncSession) -> SyncStreamScope? {
        SyncStreamScope(kind: .user)
    }

    var events: [String] {
        recordedEvents
    }

    func waitForPushCount(_ expectedCount: Int) async {
        if pushCount >= expectedCount {
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func push(context: SyncContext) throws {
        pushCount += 1
        recordedEvents.append("\(streamKey.rawValue).push.\(context.reason.rawValue)")
        waiters.forEach { $0.resume() }
        waiters.removeAll()

        if pushCount == 1 {
            throw RecordingSyncStreamError.requestedFailure
        }
    }
}

extension FailOnceSyncStream: SyncStream {}

actor RecordingSyncStream {
    nonisolated let streamKey: SyncStreamKey
    private let fails: Bool
    private var recordedEvents: [String] = []

    init(streamKey: SyncStreamKey, fails: Bool = false) {
        self.streamKey = streamKey
        self.fails = fails
    }

    nonisolated func scope(for _: SyncSession) -> SyncStreamScope? {
        SyncStreamScope(kind: .user)
    }

    var events: [String] {
        recordedEvents
    }

    func push(context: SyncContext) throws {
        recordedEvents.append("\(streamKey.rawValue).push.\(context.reason.rawValue)")

        if fails {
            throw RecordingSyncStreamError.requestedFailure
        }
    }
}

extension RecordingSyncStream: SyncStream {}

actor RetryThenSucceedPendingOperationHandler {
    nonisolated let operationKind: SyncPendingOperationKind
    private let firstFailure: any Error
    private(set) var sendCount = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []

    init(
        operationKind: SyncPendingOperationKind,
        firstFailure: any Error = RecordingSyncStreamError.requestedFailure
    ) {
        self.operationKind = operationKind
        self.firstFailure = firstFailure
    }

    func waitForSendCount(_ expectedCount: Int) async {
        if sendCount >= expectedCount {
            return
        }

        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func send(
        _ operation: PendingSyncOperationSnapshot,
        context _: SyncContext
    ) throws -> PendingSyncOperationSendResult {
        sendCount += 1
        waiters.forEach { $0.resume() }
        waiters.removeAll()

        if sendCount == 1 {
            throw firstFailure
        }

        return .succeeded
    }
}

extension RetryThenSucceedPendingOperationHandler: PendingSyncOperationHandling {}

extension SyncSession {
    static func test() -> SyncSession {
        SyncSession(userID: .testUserID)
    }
}

extension UUID {
    static let testUserID: UUID = {
        guard let id = UUID(uuidString: "11111111-1111-1111-1111-111111111111") else {
            preconditionFailure("Invalid test UUID")
        }

        return id
    }()
}
