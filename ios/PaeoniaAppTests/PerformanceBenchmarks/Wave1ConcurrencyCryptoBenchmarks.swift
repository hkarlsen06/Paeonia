import CryptoKit
import Foundation
import Synchronization
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

@Suite("PerfBench Wave 1: Concurrency, Crypto & Sync")
struct Wave1ConcurrencyCryptoBenchmarks {
    /// B1.1: Calling `PaeoniaConvexClient.query` from `@MainActor` with a large response.
    /// Before fixing SE-0461 isolation, `ContentWire.response` + JSON decoding run on `@MainActor`.
    @Test @MainActor func b1_1_convexClientMainActorCryptoAndJSON() async throws {
        let pair = EncryptionFixture.Pair()
        let bobSession = pair.session(for: pair.bob)
        let bobEncryption = PaeoniaEncryption.inMemory()
        bobEncryption.install(bobSession)

        struct Row: Codable, Sendable {
            let id: String
            let body: String
        }
        let plainEnvelope = try JSONSerialization.data(
            withJSONObject: [
                "status": "success",
                "value": (0..<400).map { i in
                    [
                        "id": PerfBench.deterministicUUID(20_000 + i).uuidString.lowercased(),
                        "body": "Sample message payload \(i) with realistic length for JSON decode benchmark on main thread."
                    ]
                }
            ]
        )

        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PerfStubURLProtocol.self]
        let token = UUID().uuidString
        PerfStubURLProtocol.register(token: token, data: plainEnvelope)
        defer { PerfStubURLProtocol.unregister(token: token) }

        let deploymentURL = try #require(URL(string: "https://bench.local/\(token)"))
        let client = PaeoniaConvexClient(
            deploymentURL: deploymentURL,
            session: URLSession(configuration: config),
            encryption: bobEncryption,
            tokenProvider: { "stub-token" }
        )

        let summary = try await PerfBench.measureMainActorAsync(
            "B1.1_ConvexClient_Query_400Rows",
            warmup: 2,
            iterations: 9,
            detail: "called from @MainActor"
        ) {
            let decoded: [Row] = try await client.query("bench:noop_query")
            #expect(decoded.count == 400)
        }
        #expect(summary.iterations == 9)
    }

    /// B1.2: `ContentCipher.init(_:)` + `open(using:)` throughput on medium & large payloads
    /// (exposes double-pass base64 re-encode validation & uncached HKDF).
    @Test func b1_2_contentCipherInitAndOpen() throws {
        let pair = EncryptionFixture.Pair()
        let aliceSession = pair.session(for: pair.alice)
        let bobSession = pair.session(for: pair.bob)

        var mediumWires: [String] = []
        mediumWires.reserveCapacity(120)
        for i in 0..<120 {
            let rowID = PerfBench.deterministicUUID(30_000 + i)
            let header = try SealedContentHeader(
                identity: aliceSession.identity,
                archive: pair.alice.archive,
                binding: ContentBinding("chat_message", object: rowID.uuidString, revision: "1")
            )
            let payload = Data("Hello from message #\(i) — testing E2EE base64 & HKDF overhead in Paeonia.".utf8)
            mediumWires.append(try ContentCipher.seal(payload, header: header, using: aliceSession))
        }

        let drawingHeader = try SealedContentHeader(
            identity: aliceSession.identity,
            archive: pair.alice.archive,
            binding: ContentBinding(
                "widget_drawing",
                object: PerfBench.deterministicUUID(31_000).uuidString,
                revision: "1"
            )
        )
        let largeWire = try ContentCipher.seal(
            PerfBench.deterministicBytes(count: 256 * 1024),
            header: drawingHeader,
            using: aliceSession
        )

        try PerfBench.measureSync("B1.2a_ContentCipher_120MediumOpen", warmup: 2, iterations: 9) {
            for wire in mediumWires {
                let cipher = try ContentCipher(wire)
                let opened = try cipher.open(using: bobSession)
                #expect(!opened.isEmpty)
            }
        }

        try PerfBench.measureSync("B1.2b_ContentCipher_256KBDrawingOpen", warmup: 2, iterations: 9) {
            let cipher = try ContentCipher(largeWire)
            let opened = try cipher.open(using: bobSession)
            #expect(opened.count == 256 * 1024)
        }
    }

    /// B1.3: `EncryptionSession.sharedKey(for:)` & `wrappingKey(for:)` repeated derivations.
    @Test func b1_3_encryptionSessionKeyDerivation() throws {
        let pair = EncryptionFixture.Pair()
        let aliceSession = pair.session(for: pair.alice)
        let bobSession = pair.session(for: pair.bob)
        let header = try SealedContentHeader(
            identity: aliceSession.identity,
            archive: pair.alice.archive,
            binding: ContentBinding("live_frame", object: PerfBench.deterministicUUID(32_000).uuidString, revision: "1")
        )

        try PerfBench.measureSync("B1.3_EncryptionSession_1000KeyLookups", warmup: 2, iterations: 9) {
            for _ in 0..<500 {
                _ = try bobSession.sharedKey(for: pair.epoch)
                _ = try bobSession.wrappingKey(for: header)
            }
        }
    }

    /// B1.4: `PendingSyncOperationDrainStream.push` called off-main should NEVER hop onto `@MainActor`.
    @Test @MainActor func b1_4_pendingSyncDrainMainThreadIsolation() async throws {
        let ownerUserID = PerfBench.deterministicUUID(40_000)
        let clientID = PerfBench.deterministicUUID(40_001)
        let store = InMemoryPendingSyncOperationRepository()
        for i in 0..<25 {
            let op = SyncClientOperation(
                id: PerfBench.deterministicUUID(41_000 + i),
                clientID: clientID,
                clientSequence: Int64(i + 1),
                localCreatedAt: Date(timeIntervalSince1970: Double(1_000 + i))
            )
            try await store.enqueue(
                PendingSyncOperationRequest(
                    ownerUserID: ownerUserID,
                    operation: op,
                    operationKind: .submitDailyAnswer,
                    idempotencyScope: "bench:\(op.id)",
                    requestData: PerfBench.deterministicBytes(count: 4_096, seed: UInt64(i + 1))
                )
            )
        }

        let probe = MainThreadHopProbeHandler(operationKind: .submitDailyAnswer)
        let stream = PendingSyncOperationDrainStream(
            handlers: [probe],
            foregroundStint: { nil }
        )
        let context = SyncContext(
            session: SyncSession(userID: ownerUserID),
            reason: .localChange,
            pendingOperationStore: store
        )

        let cpuBefore = PerfBench.currentThreadCPUMilliseconds()
        let start = ContinuousClock.now
        try await Task.detached {
            try await stream.push(context: context)
        }.value
        let wallMs = PerfBench.durationMs(start.duration(to: .now))
        let mainCPUMs = PerfBench.currentThreadCPUMilliseconds() - cpuBefore
        let mainHits = probe.mainThreadHits
        PerfBench.emit(
            PerfBench.Summary(
                name: "B1.4_PendingSyncDrain_25Ops",
                iterations: 1,
                minMs: wallMs,
                medianMs: wallMs,
                p95Ms: wallMs,
                meanMs: wallMs,
                mainThreadCPUMs: mainCPUMs,
                detail: "handlerMainThreadHits=\(mainHits)/25"
            )
        )
        #expect(probe.totalCalls == 25)
    }

    /// B1.5: `DeliveredNotifications.remove` called off-main with 200 notifications & 100 obsolete.
    @Test @MainActor func b1_5_deliveredNotificationsRemove() async throws {
        let refs = (0..<200).map { i in
            DeliveredNotificationReference(
                identifier: "notif-\(i)",
                userInfo: ["notification_id": PerfBench.deterministicUUID(50_000 + i).uuidString.lowercased()]
            )
        }
        let toRemove = Array(refs.prefix(100))
        let center = StubDeliveredNotificationCenter(current: refs)

        let summary = await PerfBench.measureMainActorAsync(
            "B1.5_DeliveredNotifications_Remove100of200",
            warmup: 2,
            iterations: 9,
            detail: "off-main call"
        ) {
            await Task.detached {
                await DeliveredNotifications.remove(toRemove, from: center)
            }.value
        }
        #expect(summary.iterations == 9)
        let mainHits = center.mainThreadHits
        PerfBench.emitMetric("B1.5_DeliveredNotifications_MainThreadHits", value: Double(mainHits), detail: "hits=\(mainHits)")
    }

    /// B1.6: `SiriChats.snapshot` with 20 threads × 40 messages (800 messages) called from `@MainActor`.
    @Test @MainActor func b1_6_siriChatsSnapshotMainActorCPU() async throws {
        let owner = UUID()
        let partner = PerfBench.deterministicUUID(60_001)
        let couple = PerfBench.deterministicUUID(60_002)
        let tempDir = PerfBench.tempDirectory("SiriChats")
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let chatCache = FileThreadChatCache(directoryURL: tempDir)
        let chatService = ThreadChatService(
            gateway: ChatTestGateway(
                threadID: PerfBench.deterministicUUID(60_999),
                messageID: PerfBench.deterministicUUID(60_998)
            ),
            cache: chatCache,
            pendingOperationStore: InMemoryPendingSyncOperationRepository()
        )
        let baseDate = Date(timeIntervalSince1970: 1_750_000_000)

        var summaries: [ThreadChatSummary] = []
        var memories: [MemoryRecord] = []
        for t in 0..<20 {
            let memoryID = PerfBench.deterministicUUID(61_000 + t)
            let threadID = PerfBench.deterministicUUID(62_000 + t)
            var messages: [ThreadChatMessage] = []
            messages.reserveCapacity(40)
            for m in 0..<40 {
                let msg = ThreadChatMessage(
                    id: PerfBench.deterministicUUID(63_000 + t * 100 + m),
                    threadID: threadID,
                    subjectID: memoryID,
                    senderUserID: m.isMultiple(of: 2) ? owner : partner,
                    body: "Memory chat message \(t)-\(m) discussing dinner and weekend plans together.",
                    createdAt: baseDate.addingTimeInterval(Double(m * 60)),
                    clientOperationID: nil,
                    delivery: .sent
                )
                messages.append(msg)
            }
            await chatCache.saveMessages(messages, ownerUserID: owner, subjectID: memoryID)
            guard let last = messages.last else { continue }
            summaries.append(
                ThreadChatSummary(
                    threadID: threadID,
                    coupleID: couple,
                    subject: .memory(memoryID),
                    createdAt: baseDate,
                    updatedAt: last.createdAt,
                    lastMessageID: last.id,
                    lastMessageAt: last.createdAt,
                    lastMessageSenderUserID: last.senderUserID,
                    lastMessageBody: last.body,
                    isPrivateTopic: false
                )
            )
            let snap = MemorySnapshot(
                ownerUserID: owner,
                memoryID: memoryID,
                coupleID: couple,
                title: "Trip \(t)",
                memoryDate: "2026-06-\(String(format: "%02d", (t % 28) + 1))",
                place: nil,
                createdByUserID: owner,
                lastEditedByUserID: owner,
                revision: 1,
                moderationStatus: .visible,
                deletedAt: nil,
                createdAt: baseDate,
                updatedAt: baseDate,
                syncUpdatedAt: baseDate,
                ownNote: nil,
                partnerNote: nil,
                visibleMemoryMediaIDs: [],
                visibleMediaAssetIDs: [],
                media: [],
                threadID: threadID,
                visitID: nil
            )
            memories.append(MemoryRecord(snapshot: snap, localUpdatedAt: baseDate))
        }
        await chatCache.saveSummaries(summaries, ownerUserID: owner)

        let coupleInfo = SiriCouple(
            ownerUserID: owner, coupleID: couple, partnerUserID: partner, partnerName: "Alex"
        )

        let summary = await PerfBench.measureMainActorAsync(
            "B1.6_SiriChats_800Messages_20Threads",
            warmup: 1,
            iterations: 5
        ) {
            let snapshot = await SiriChats.snapshot(
                for: coupleInfo,
                preloadedMemories: memories,
                service: chatService
            )
            #expect(snapshot.messages.count == 800)
        }
        #expect(summary.iterations == 5)
    }
}

// MARK: - Helpers

private nonisolated final class PerfStubURLProtocol: URLProtocol, @unchecked Sendable {
    private static let responses = Mutex<[String: Data]>([:])

    static func register(token: String, data: Data) {
        responses.withLock { $0[token] = data }
    }

    static func unregister(token: String) {
        _ = responses.withLock { $0.removeValue(forKey: token) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let components = request.url?.pathComponents ?? []
        let token = components.count > 1 ? components[1] : ""
        let data = Self.responses.withLock { $0[token] } ?? Data()
        let url = request.url ?? URL(fileURLWithPath: "/")
        if let response = HTTPURLResponse(
            url: url,
            statusCode: 200,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private nonisolated final class MainThreadHopProbeHandler: PendingSyncOperationHandling, @unchecked Sendable {
    let operationKind: SyncPendingOperationKind
    private let state = Mutex<(mainHits: Int, total: Int)>((0, 0))

    var mainThreadHits: Int { state.withLock { $0.mainHits } }
    var totalCalls: Int { state.withLock { $0.total } }

    init(operationKind: SyncPendingOperationKind) {
        self.operationKind = operationKind
    }

    func send(_ operation: PendingSyncOperationSnapshot, context _: SyncContext) async throws -> PendingSyncOperationSendResult {
        let onMain = PerfBench.isRunningOnMainThread()
        state.withLock {
            $0.total += 1
            if onMain { $0.mainHits += 1 }
        }
        _ = operation.requestData?.count
        return .succeeded
    }
}

private nonisolated final class StubDeliveredNotificationCenter: DeliveredNotificationCenter, @unchecked Sendable {
    let current: [DeliveredNotificationReference]
    private let hits = Mutex<Int>(0)
    var mainThreadHits: Int { hits.withLock { $0 } }

    init(current: [DeliveredNotificationReference]) {
        self.current = current
    }

    func notifications() async -> [DeliveredNotificationReference] {
        if PerfBench.isRunningOnMainThread() { hits.withLock { $0 += 1 } }
        return current
    }

    func remove(identifiers _: [String]) async {
        if PerfBench.isRunningOnMainThread() { hits.withLock { $0 += 1 } }
    }
}
