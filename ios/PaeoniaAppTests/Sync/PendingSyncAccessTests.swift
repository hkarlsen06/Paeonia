import Foundation
import SwiftData
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct PendingSyncAccessTests {
    @Test(arguments: [false, true])
    func lockWaitsWithoutSpendingAttemptsThenForegroundResumes(swiftData: Bool) async throws {
        let fixture = try Fixture(swiftData: swiftData)
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let handler = Handler()
        let stream = fixture.stream(handler)
        fixture.keys.lock()
        for _ in 0..<6 { try await stream.push(context: fixture.context()) }

        let waiting = try #require(try await fixture.pending().first)
        #expect(waiting.lastFailureKind == .awaitingAccess)
        #expect(waiting.attemptCount == 0)
        #expect(waiting.timedOutAttempts == 0)
        #expect(waiting.failedWhileOnline == false)
        let networkRetry = PendingSyncOperationRetryPolicy().nextRetryDate(attemptNumber: 1, now: Date(), scale: 1)
        #expect(waiting.nextRetryAt ?? .distantPast > networkRetry)
        #expect(await handler.rescued.isEmpty)

        fixture.unlock()
        try await stream.push(context: fixture.context(.localChange))
        #expect(await handler.sent.isEmpty)
        try await stream.push(context: fixture.context(.foreground))
        let sent = try #require(await handler.sent.first)
        #expect(sent.operation == request.operation)
        #expect(sent.idempotencyScope == request.idempotencyScope)
        #expect(sent.requestData == request.requestData)
        #expect(await handler.completed == [request.operation.id])
        #expect(try await fixture.pending().isEmpty)
    }

    @Test func interruptedAccessPreservesPriorFailuresAndDraftRescue() async throws {
        let fixture = try Fixture(swiftData: true)
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let deferred: [any Error] = [
            ContentProtectionError.locked, ContentProtectionError.missingKey, ContentProtectionError.revoked,
            ContentProtectionError.unverified, ContentProtectionError.staleRevision,
            PaeoniaConvexError.notAuthenticated,
            URLError(.cannotLoadFromNetwork),
            PaeoniaConvexError.http(status: 401, body: ""),
            PaeoniaConvexError.server(code: "42501", message: "authenticated user required"),
            PaeoniaConvexError.server(code: "42501", message: "verified encryption required")
        ]
        let refusal = Handler { _, _ in throw ContentProtectionError.invalidSignature }
        let stream = fixture.stream(refusal)
        try await stream.push(context: fixture.context())
        for error in deferred {
            let blocked = Handler { _, _ in throw error }
            try await fixture.stream(blocked).push(context: fixture.context())
            let queued = try #require(try await fixture.pending().first)
            #expect(queued.attemptCount == 1)
            #expect(queued.lastFailureKind == .interrupted)
            #expect(await blocked.rescued.isEmpty)
        }

        for _ in 0..<3 { try await stream.push(context: fixture.context()) }
        #expect(await refusal.rescued == [request.operation.id])
        #expect(try await fixture.pending().isEmpty)
    }

    @Test func aLostAcknowledgementReusesTheExactSealAfterUnlock() async throws {
        let fixture = try Fixture()
        defer { try? fixture.keys.purge() }
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let wires = Mutex<[String]>([])
        let handler = Handler { operation, _ in
            let binding = ContentBinding("sync_test", object: "item", revision: operation.operation.id.uuidString)
            let wire = try fixture.keys.sealText("Synthetic reply", for: binding)
            let first = wires.withLock {
                $0.append(wire)
                return $0.count == 1
            }
            if first {
                fixture.keys.lock()
                throw ContentProtectionError.revoked
            }
            return .succeeded
        }
        let stream = fixture.stream(handler)
        try await stream.push(context: fixture.context())
        try await stream.push(context: fixture.context())
        let queued = try #require(try await fixture.pending().first)
        #expect(queued.attemptCount == 0)
        #expect(queued.lastFailureKind == .interrupted)
        #expect(try await !fixture.store.discardUnsent(clientOperationID: request.operation.id))
        fixture.unlock()
        try await stream.push(context: fixture.context(.startup))
        #expect(wires.withLock { $0.count == 2 && $0[0] == $0[1] })
        #expect(await handler.sent.map(\.operation.id) == [request.operation.id, request.operation.id])
    }

    @Test func aDifferentAccountOrUnverifiedRelationshipCannotStartASend() async throws {
        let fixture = try Fixture()
        try await fixture.store.enqueue(fixture.request(couple: fixture.pair.couple))
        let handler = Handler()
        let stream = fixture.stream(handler)
        let session = SyncSession(userID: fixture.owner, relationshipCoupleID: fixture.pair.couple)
        try await stream.push(context: fixture.context(session: session))
        fixture.keys.install(fixture.pair.session(for: fixture.pair.bob))
        try await stream.push(context: fixture.context())
        fixture.unlock()
        let other = SyncSession(userID: UUID(), activeCoupleID: fixture.pair.couple)
        try await stream.push(context: fixture.context(session: other))
        #expect(await handler.sent.isEmpty)
        #expect(try await fixture.pending().first?.attemptCount == 0)
        try await stream.push(context: fixture.context(.startup))
        #expect(await handler.sent.count == 1)
    }

    @Test func replacementSessionCannotSealOrAcknowledgeAnOldSend() async throws {
        let fixture = try Fixture()
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let handler = Handler { _, _ in
            #expect(PaeoniaEncryption.pendingIdentity?.userID == fixture.owner)
            fixture.keys.install(fixture.pair.session(for: fixture.pair.bob))
            #expect(throws: ContentProtectionError.revoked) { try fixture.keys.requireIdentity() }
            return .succeeded
        }
        try await fixture.stream(handler).push(context: fixture.context())
        #expect(await handler.completed.isEmpty)
        #expect(await handler.rescued.isEmpty)
        let waiting = try #require(try await fixture.pending().first)
        #expect(waiting.attemptCount == 0)
        #expect(waiting.operation == request.operation)
        #expect(PaeoniaEncryption.pendingIdentity == nil)
    }

    @Test func conflictingDestinationsAndLegacyUnknownDestinationsStayLocal() async throws {
        let fixture = try Fixture(swiftData: true)
        let first = UUID()
        let current = fixture.pair.couple
        let old = fixture.request(couple: first)
        let unbound = fixture.request()
        let conflict = fixture.request(couple: current, json: #"{"coupleID":"\#(first)"}"#)
        let mixed = fixture.request(json: #"{"uploads":[{"coupleID":"\#(current)"},{"coupleID":"\#(first)"}]}"#)
        let own = fixture.request(json: #"{"upload":{"coupleID":"\#(current)"}}"#)
        for request in [old, unbound, conflict, mixed, own] { try await fixture.store.enqueue(request) }
        let handler = Handler()
        try await fixture.stream(handler).push(context: fixture.context())
        #expect(await handler.sent.map(\.operation.id) == [own.operation.id])
        #expect(await handler.rescued.isEmpty)
        let local = try await fixture.pending()
        #expect(local.count == 4)
        #expect(local.allSatisfy { $0.attemptCount == 0 && $0.lastFailureKind == .awaitingAccess })
    }

    @Test func accountChangesDuringTokenLookupNeverReachTransport() async throws {
        let fixture = try Fixture()
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [UnexpectedTransport.self]
        let session = URLSession(configuration: configuration)
        defer { session.invalidateAndCancel() }
        let endpoint = try #require(URL(string: "https://queue.invalid"))
        let client = PaeoniaConvexClient(deploymentURL: endpoint, session: session, encryption: fixture.keys) {
            fixture.keys.install(fixture.pair.session(for: fixture.pair.bob))
            return "synthetic"
        }
        let handler = Handler { _, _ in
            try await client.mutation("test:queued")
            return .succeeded
        }
        try await fixture.stream(handler).push(context: fixture.context())
        let waiting = try #require(try await fixture.pending().first)
        #expect(waiting.operation == request.operation)
        #expect(waiting.lastFailureKind == .interrupted)
        #expect(try fixture.keys.requireIdentity().userID == fixture.pair.bob.id)
        #expect(await handler.completed.isEmpty)
    }

    @Test(arguments: [false, true])
    func aNewPartnerCannotSeeOrReceiveThePreviousQueue(swiftData: Bool) async throws {
        let fixture = try Fixture(swiftData: swiftData)
        let original = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(original)
        let otherPair = EncryptionFixture.Pair()
        let otherKeys = otherPair.session(for: fixture.pair.alice)
        fixture.keys.install(otherKeys)
        let newMessage = fixture.request(couple: otherPair.couple)
        try await fixture.store.enqueue(newMessage)
        let visible = try await PaeoniaEncryption.$pendingIdentity.withValue(otherKeys.identity) {
            try await fixture.pending()
        }
        #expect(visible.map(\.operation.id) == [newMessage.operation.id])

        let handler = Handler()
        let session = SyncSession(userID: fixture.owner, activeCoupleID: otherPair.couple)
        try await fixture.stream(handler).push(context: fixture.context(session: session))
        #expect(await handler.sent.map(\.operation.id) == [newMessage.operation.id])
        #expect(try await fixture.pending().first?.operation == original.operation)
    }

    @Test func cancellationDuringAnAccountChangeCannotAcknowledgeOrRestoreADraft() async throws {
        let fixture = try Fixture()
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let started = AsyncStream.makeStream(of: Void.self)
        let release = AsyncStream.makeStream(of: Void.self)
        let handler = Handler { _, _ in
            started.continuation.yield()
            for await _ in release.stream { break }
            return .succeeded
        }
        let run = Task {
            defer { started.continuation.finish() }
            try await fixture.stream(handler).push(context: fixture.context())
        }
        for await _ in started.stream { break }
        fixture.keys.install(fixture.pair.session(for: fixture.pair.bob))
        run.cancel()
        release.continuation.finish()
        await #expect(throws: CancellationError.self) { try await run.value }
        #expect(await handler.completed.isEmpty)
        #expect(await handler.rescued.isEmpty)
        let remaining = try #require(try await fixture.pending().first)
        #expect(remaining.operation == request.operation)
        #expect(remaining.attemptCount == 0)
        #expect(remaining.status == .failedRetryable)
    }

    @Test(arguments: [false, true])
    func cancelledWriteCannotBeRevivedByLateAccessFailure(swiftData: Bool) async throws {
        let fixture = try Fixture(swiftData: swiftData)
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let handler = Handler { operation, context in
            try await context.pendingOperationStore.markTerminalFailure(
                clientOperationID: operation.operation.id, errorDescription: "Taken back", at: Date()
            )
            throw ContentProtectionError.locked
        }
        let stream = fixture.stream(handler)
        try await stream.push(context: fixture.context())
        try await stream.push(context: fixture.context())
        #expect(try await fixture.pending().isEmpty)
        #expect(await handler.sent.count == 1)
        #expect(await handler.rescued.isEmpty)
    }
}

private nonisolated struct Fixture: Sendable {
    let pair = EncryptionFixture.Pair()
    let keys = PaeoniaEncryption(
        retries: ContentRetryStore(directory: .temporaryDirectory.appending(path: UUID().uuidString))
    )
    let store: any PendingSyncOperationPersisting
    var owner: UUID { pair.alice.id }

    init(swiftData: Bool = false) throws {
        if swiftData {
            let localStore = try PaeoniaLocalStore(inMemory: true)
            store = SwiftDataPendingSyncOperationRepository(container: localStore.container)
        } else {
            store = InMemoryPendingSyncOperationRepository()
        }
        unlock()
    }

    func unlock() {
        keys.install(pair.session(for: pair.alice))
    }

    func stream(_ handler: Handler) -> PendingSyncOperationDrainStream {
        PendingSyncOperationDrainStream(
            handlers: [handler],
            access: PendingSyncAccess { try keys.requireIdentity() }
        )
    }

    func context(_ reason: SyncRequestReason = .manualRefresh, session: SyncSession? = nil) -> SyncContext {
        SyncContext(
            session: session ?? SyncSession(userID: owner, activeCoupleID: pair.couple),
            reason: reason,
            pendingOperationStore: store
        )
    }

    func request(couple: UUID? = nil, json: String = #"{"body":"Synthetic reply"}"#) -> PendingSyncOperationRequest {
        PendingSyncOperationRequest(
            ownerUserID: owner,
            operation: SyncClientOperation(clientID: UUID(), clientSequence: 1, localCreatedAt: .distantPast),
            operationKind: .sendThreadMessage,
            idempotencyScope: "thread-chat/item",
            requestData: Data(json.utf8),
            coupleID: couple
        )
    }

    func pending() async throws -> [PendingSyncOperationSnapshot] {
        try await store.inFlightOperations(ownerUserID: owner, kind: .sendThreadMessage)
    }
}

private actor Handler: PendingSyncOperationHandling {
    typealias Send = @Sendable (
        PendingSyncOperationSnapshot, SyncContext
    ) async throws -> PendingSyncOperationSendResult
    nonisolated let operationKind = SyncPendingOperationKind.sendThreadMessage
    nonisolated let showsGivenUpWrites = true
    private let perform: Send
    private(set) var sent: [PendingSyncOperationSnapshot] = []
    private(set) var rescued: [UUID] = []
    private(set) var completed: [UUID] = []

    init(_ perform: @escaping Send = { _, _ in .succeeded }) {
        self.perform = perform
    }

    func send(
        _ operation: PendingSyncOperationSnapshot, context: SyncContext
    ) async throws -> PendingSyncOperationSendResult {
        sent.append(operation)
        return try await perform(operation, context)
    }

    func gaveUp(on operation: PendingSyncOperationSnapshot, context _: SyncContext) {
        rescued.append(operation.operation.id)
    }

    func didRecordSuccess(of operation: PendingSyncOperationSnapshot) {
        completed.append(operation.operation.id)
    }
}

private nonisolated final class UnexpectedTransport: URLProtocol, @unchecked Sendable {
    override static func canInit(with _: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Issue.record("A queued request reached transport after a session handover")
        client?.urlProtocol(self, didFailWithError: URLError(.cancelled))
    }

    override func stopLoading() {}
}

extension PendingSyncAccessTests {
    @Test(arguments: [false, true])
    func aMissingReceiptPastRetentionRescuesTheDraftWithoutSendingOrGivingUpTwice(swiftData: Bool) async throws {
        let fixture = try Fixture(swiftData: swiftData)
        defer { try? fixture.keys.purge() }
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let handler = Handler { _, _ in throw RotationRequired(previousEpoch: UUID()) }
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler], access: PendingSyncAccess { try fixture.keys.requireIdentity() },
            receiptLookup: { _, _, _ in throw ContentProtectionError.expired }
        )
        try await stream.push(context: fixture.context())
        try await stream.push(context: fixture.context())
        #expect(await handler.sent.count == 1)
        #expect(await handler.completed.isEmpty)
        #expect(await handler.rescued == [request.operation.id])
        #expect(try await fixture.pending().isEmpty)
    }

    @Test(arguments: [false, true])
    func aLostReplyIsCheckedBeforeReissuingAnOperationAfterRotation(committed: Bool) async throws {
        let fixture = try Fixture()
        defer { try? fixture.keys.purge() }
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let previous = UUID()
        let handler = Handler { _, _ in
            guard PaeoniaEncryption.retryAfterRotation else { throw RotationRequired(previousEpoch: previous) }
            #expect(PaeoniaEncryption.retryEpoch == previous)
            return .succeeded
        }
        let count = Mutex(0)
        let expected = try fixture.keys.requireIdentity()
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler], access: PendingSyncAccess { try fixture.keys.requireIdentity() },
            receiptLookup: { operation, kind, prior in
                #expect(kind == "send_thread_message")
                #expect(operation == request.operation)
                #expect(PaeoniaEncryption.pendingIdentity == expected)
                #expect(prior == previous)
                count.withLock { $0 += 1 }
                return OperationAcknowledgment(committed: committed)
            }
        )
        try await stream.push(context: fixture.context())
        #expect(count.withLock { $0 } == 1)
        #expect(await handler.sent.count == (committed ? 1 : 2))
        #expect(await handler.completed == [request.operation.id])
        #expect(try await fixture.pending().isEmpty)
        #expect(PaeoniaEncryption.retryEpoch == nil)
    }

    @Test(arguments: [false, true])
    func aFailedReceiptOrAChangedAccountKeepsTheOldOperationWaiting(changeAccount: Bool) async throws {
        let fixture = try Fixture()
        defer { try? fixture.keys.purge() }
        let request = fixture.request(couple: fixture.pair.couple)
        try await fixture.store.enqueue(request)
        let handler = Handler { _, _ in throw RotationRequired(previousEpoch: UUID()) }
        let stream = PendingSyncOperationDrainStream(
            handlers: [handler], access: PendingSyncAccess { try fixture.keys.requireIdentity() },
            receiptLookup: { _, _, _ in
                guard changeAccount else { throw URLError(.timedOut) }
                fixture.keys.install(fixture.pair.session(for: fixture.pair.bob))
                return OperationAcknowledgment(committed: true)
            }
        )
        try await stream.push(context: fixture.context())
        #expect(await handler.sent.count == 1)
        #expect(await handler.completed.isEmpty)
        #expect(await handler.rescued.isEmpty)
        let queued = try #require(try await fixture.pending().first)
        #expect(queued.operation == request.operation)
        #expect(queued.lastFailureKind == .interrupted)
        #expect(queued.attemptCount == 0)
    }
}
