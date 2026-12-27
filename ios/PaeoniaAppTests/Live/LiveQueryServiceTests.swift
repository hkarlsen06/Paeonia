@preconcurrency import ConvexMobile
import Foundation
import Testing
@testable import PaeoniaApp
@testable import PaeoniaCrypto

struct LiveQueryServiceTests {
    private struct Row: Decodable, Sendable, Equatable {
        let displayName: String
        let streak: Int
        let updatedAt: Date

        enum CodingKeys: String, CodingKey {
            case displayName = "display_name"
            case streak
            case updatedAt = "updated_at"
        }
    }

    private static let rowJSON = #"{"display_name":"Alex","streak":5,"updated_at":"2026-05-01T10:00:00.123Z"}"#

    /// Plays one script per `updates` call. A script emits events and either
    /// fails or stays open until the consumer cancels.
    private final class ScriptedTransport: LiveQueryTransport, @unchecked Sendable {
        enum Ending {
            case fail(any Error)
            case finish
            case stayOpen
        }

        struct Script {
            var events: [LiveTransportEvent]
            var ending: Ending

            init(values: [String], ending: Ending) {
                self.init(events: values.map { .value(Data($0.utf8)) }, ending: ending)
            }

            init(events: [LiveTransportEvent], ending: Ending) {
                self.events = events
                self.ending = ending
            }
        }

        private let scripts: LockedBox<[Script]>
        let openedPaths = LockedBox<[String]>([])
        let openedArgs = LockedBox<[[String: String]]>([])
        let terminations = LockedBox(0)

        init(_ scripts: [Script]) {
            self.scripts = LockedBox(scripts)
        }

        func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
            openedPaths.mutate { $0.append(path) }
            openedArgs.mutate { $0.append(args) }
            var script: Script?
            scripts.mutate { remaining in
                script = remaining.isEmpty ? nil : remaining.removeFirst()
            }
            return AsyncThrowingStream { continuation in
                continuation.onTermination = { [terminations] _ in
                    terminations.mutate { $0 += 1 }
                }
                guard let script else {
                    return
                }
                for event in script.events {
                    continuation.yield(event)
                }
                switch script.ending {
                case let .fail(error):
                    continuation.finish(throwing: error)
                case .finish:
                    continuation.finish()
                case .stayOpen:
                    break
                }
            }
        }
    }

    private static func makeService(
        _ transport: ScriptedTransport,
        delays: LockedBox<[Duration]> = LockedBox([])
    ) -> LiveQueryService {
        LiveQueryService(
            transport: transport,
            backoff: LiveBackoff(base: .seconds(1), cap: .seconds(8)),
            sleep: { delay in
                delays.mutate { $0.append(delay) }
                try await Task.sleep(for: .milliseconds(1))
            },
            jitter: { 1 },
            reconnects: nil
        )
    }

    @Test func decodesSnakeCaseFieldsDatesAndWholeNumbers() async throws {
        let transport = ScriptedTransport([.init(values: [Self.rowJSON], ending: .stayOpen)])
        let service = Self.makeService(transport)
        var iterator = service.subscribe("users:get_row", as: Row.self).makeAsyncIterator()

        let first = await iterator.next()

        guard case let .value(row)? = first else {
            Issue.record("Expected a value, got \(String(describing: first))")
            return
        }
        #expect(row.displayName == "Alex")
        #expect(row.streak == 5)
        #expect(abs(row.updatedAt.timeIntervalSince1970 - 1_777_629_600.123) < 0.001)
        #expect(transport.openedPaths.value == ["users:get_row"])
    }

    @Test func passesEncodedArgumentsToTheTransport() async {
        let transport = ScriptedTransport([.init(values: ["1"], ending: .stayOpen)])
        var iterator = Self.makeService(transport)
            .subscribe("a:b", args: ["p_note": "hi", "p_count": 3.0], as: Int.self)
            .makeAsyncIterator()

        _ = await iterator.next()

        #expect(transport.openedArgs.value == [["p_note": "\"hi\"", "p_count": "3"]])
    }

    @Test func mapsFunctionErrorsAndResubscribesWithBackoff() async {
        let serverError = PaeoniaConvexError.server(code: "53300", message: "too many requests")
        let transport = ScriptedTransport([
            .init(values: ["1"], ending: .fail(serverError)),
            .init(values: [], ending: .fail(serverError)),
            .init(values: ["2"], ending: .stayOpen),
        ])
        let delays = LockedBox<[Duration]>([])
        var iterator = Self.makeService(transport, delays: delays)
            .subscribe("a:b", as: Int.self)
            .makeAsyncIterator()

        var events: [String] = []
        while events.count < 4, let item = await iterator.next() {
            switch item {
            case let .value(number):
                events.append("value \(number)")
            case let .failure(error):
                events.append(error as? PaeoniaConvexError == serverError ? "server error" : "other error")
            }
        }

        #expect(events.prefix(4) == ["value 1", "server error", "server error", "value 2"])
        // The first retry follows a value, so the attempt counter reset. The
        // second retry follows a failure with no value, so it waits longer.
        #expect(delays.value.prefix(2) == [.seconds(1), .seconds(2)])
        #expect(transport.openedPaths.value.count == 3)
    }

    @Test func aStreamThatEndsWithoutAnErrorIsResubscribed() async {
        let transport = ScriptedTransport([
            .init(values: ["1"], ending: .finish),
            .init(values: ["2"], ending: .stayOpen),
        ])
        var iterator = Self.makeService(transport).subscribe("a:b", as: Int.self).makeAsyncIterator()

        var events: [String] = []
        while events.count < 3, let item = await iterator.next() {
            switch item {
            case let .value(number):
                events.append("value \(number)")
            case let .failure(error):
                events.append(error as? LiveQueryError == .ended ? "ended" : "other")
            }
        }

        #expect(events == ["value 1", "ended", "value 2"])
    }

    @Test func aDroppedSocketReportsAFailureAndKeepsTheSubscriptionWithoutBackoff() async {
        let transport = ScriptedTransport([
            .init(events: [.value(Data("1".utf8)), .interrupted, .value(Data("2".utf8))], ending: .stayOpen),
            // Read only by a resubscribe, so this test fails instead of hanging.
            .init(values: ["2"], ending: .stayOpen),
        ])
        let delays = LockedBox<[Duration]>([])
        var iterator = Self.makeService(transport, delays: delays)
            .subscribe("a:b", as: Int.self)
            .makeAsyncIterator()

        var events: [String] = []
        while events.count < 3, let item = await iterator.next() {
            switch item {
            case let .value(number):
                events.append("value \(number)")
            case let .failure(error):
                events.append(error as? LiveQueryError == .interrupted ? "interrupted" : "other")
            }
        }

        #expect(events == ["value 1", "interrupted", "value 2"])
        // ConvexMobile sends the open subscription again on reconnect. Opening
        // another one would run the query twice, and a backoff would delay the screen.
        #expect(transport.openedPaths.value.count == 1)
        #expect(delays.value.isEmpty)
    }

    @Test func aDecoderFailureCannotRetainMessageContent() async {
        struct Rejected: Decodable {
            nonisolated init(from decoder: Decoder) throws {
                let value = try decoder.singleValueContainer().decode(String.self)
                throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: value))
            }
        }
        let transport = ScriptedTransport([.init(values: [#""synthetic-private-content""#], ending: .stayOpen)])
        var iterator = Self.makeService(transport).subscribe("a:b", as: Rejected.self).makeAsyncIterator()
        guard case .failure(let error)? = await iterator.next() else {
            Issue.record("Rejected item did not report a decoding error")
            return
        }
        #expect(error as? LiveQueryError == .decoding)
        #expect(!String(describing: error).contains("synthetic-private-content"))
    }

    @Test func aResultThatDoesNotDecodeIsReportedAndTheSubscriptionContinues() async {
        let transport = ScriptedTransport([
            .init(values: [#"{"unexpected":true}"#, Self.rowJSON], ending: .stayOpen),
        ])
        var iterator = Self.makeService(transport).subscribe("a:b", as: Row.self).makeAsyncIterator()

        let first = await iterator.next()
        let second = await iterator.next()

        guard case let .failure(error)? = first, case .decoding? = error as? LiveQueryError else {
            Issue.record("Expected a decoding failure, got \(String(describing: first))")
            return
        }
        guard case .value? = second else {
            Issue.record("Expected a value after the failure, got \(String(describing: second))")
            return
        }
        #expect(transport.openedPaths.value.count == 1)
    }

    @Test func cancellingTheConsumerCancelsTheUpstreamSubscription() async {
        let transport = ScriptedTransport([.init(values: ["1"], ending: .stayOpen)])
        let service = Self.makeService(transport)
        let consumer = Task {
            for await _ in service.subscribe("a:b", as: Int.self) {}
        }
        #expect(await waitUntil { transport.openedPaths.value.count == 1 })

        consumer.cancel()
        await consumer.value

        #expect(await waitUntil { transport.terminations.value >= 1 })
        // No resubscribe after cancellation.
        try? await Task.sleep(for: .milliseconds(50))
        #expect(transport.openedPaths.value.count == 1)
    }

    @Test func cancellingDuringBackoffStopsWithoutResubscribing() async {
        let transport = ScriptedTransport([
            .init(values: [], ending: .fail(PaeoniaConvexError.notAuthenticated)),
        ])
        let service = LiveQueryService(
            transport: transport,
            sleep: { _ in try await Task.sleep(for: .seconds(60)) }
        )
        let failures = LockedBox(0)
        let consumer = Task {
            for await item in service.subscribe("a:b", as: Int.self) {
                if case .failure = item {
                    failures.mutate { $0 += 1 }
                }
            }
        }
        #expect(await waitUntil { failures.value == 1 })

        consumer.cancel()
        await consumer.value

        #expect(transport.openedPaths.value.count == 1)
    }

    // MARK: - Error mapping

    @Test func convexErrorPayloadMapsToServerCodeAndMessage() {
        let mapped = ConvexLiveErrorMapping.map(
            .ConvexError(data: #"{"code":"23514","message":"stale location update"}"#)
        )

        #expect(mapped as? PaeoniaConvexError == .server(code: "23514", message: "stale location update"))
    }

    @Test func convexErrorWithAStringPayloadKeepsTheText() {
        let mapped = ConvexLiveErrorMapping.map(.ConvexError(data: #""plain failure""#))

        #expect(mapped as? PaeoniaConvexError == .server(code: nil, message: "plain failure"))
    }

    @Test func serverAndInternalErrorsMapToTheirOwnCases() {
        #expect(
            ConvexLiveErrorMapping.map(.ServerError(msg: "Uncaught Error: boom")) as? PaeoniaConvexError
                == .server(code: nil, message: "Uncaught Error: boom")
        )
        #expect(
            ConvexLiveErrorMapping.map(.InternalError(msg: "socket closed")) as? LiveQueryError
                == .transport
        )
    }
}

extension LiveQueryServiceTests {
    @Test func aRefusalForMissingAccessEndsTheStreamWithoutRetrying() async {
        let refusal = PaeoniaConvexError.server(code: "42501", message: "active entitled couple access is required")
        let transport = ScriptedTransport([
            .init(values: ["1"], ending: .fail(refusal)),
            .init(values: ["2"], ending: .stayOpen),
        ])
        let delays = LockedBox<[Duration]>([])
        let stream = Self.makeService(transport, delays: delays).subscribe("a:b", as: Int.self)

        var events: [String] = []
        for await item in stream {
            switch item {
            case let .value(number):
                events.append("value \(number)")
            case let .failure(error):
                events.append(error as? PaeoniaConvexError == refusal ? "refused" : "other error")
            }
        }

        #expect(events == ["value 1", "refused"])
        #expect(delays.value.isEmpty)
        #expect(transport.openedPaths.value.count == 1)
    }

    @Test func networkReconnectWakesRetryBackoffImmediately() async {
        let transport = ScriptedTransport([
            .init(values: [], ending: .fail(LiveQueryError.transport)),
            .init(values: ["42"], ending: .stayOpen),
        ])
        let (reconnectStream, reconnectContinuation) = AsyncStream<Void>.makeStream()
        let service = LiveQueryService(
            transport: transport,
            backoff: LiveBackoff(base: .seconds(30), cap: .seconds(30)),
            sleep: { _ in try await Task.sleep(for: .seconds(30)) },
            jitter: { 1 },
            reconnects: { reconnectStream }
        )
        var iterator = service.subscribe("a:b", as: Int.self).makeAsyncIterator()

        let first = await iterator.next()
        guard case .failure? = first else {
            Issue.record("Expected initial transport failure")
            return
        }
        reconnectContinuation.yield(())
        guard await waitUntil({ transport.openedPaths.value.count == 2 }) else {
            Issue.record("The reconnect did not wake the retry")
            return
        }
        let recovered = await iterator.next()
        guard case let .value(value)? = recovered else {
            Issue.record("Expected immediate recovery on reconnect")
            return
        }
        #expect(value == 42)
    }

    @Test func reconnectCannotReuseAReaderProofAfterLock() async throws {
        let pair = EncryptionFixture.Pair()
        var session = pair.session(for: pair.alice)
        session.hasReplacedKeys = true
        let keys = PaeoniaEncryption.inMemory()
        keys.install(session)
        let transport = ScriptedTransport([
            .init(values: [], ending: .fail(LiveQueryError.transport)),
            .init(values: ["null"], ending: .stayOpen),
        ])
        let signal = AsyncStream<Void>.makeStream()
        let service = LiveQueryService(
            transport: transport, encryption: keys,
            sleep: { _ in try await Task.sleep(for: .seconds(30)) },
            reconnects: { signal.stream }
        )
        var iterator = service.subscribe("stories:get_stories", as: Int?.self).makeAsyncIterator()
        guard case .failure? = await iterator.next() else {
            Issue.record("Expected a dropped subscription")
            return
        }
        try #require(transport.openedArgs.value.first?["p_reader"] != nil)
        keys.lock()
        keys.install(session)
        signal.continuation.yield(())
        // Leave the consumer idle so its own generation check cannot mask a stale resubscription.
        let replayed = await waitUntil(timeout: .milliseconds(250)) { transport.openedPaths.value.count > 1 }
        #expect(!replayed)
        #expect(await iterator.next() == nil)
    }

    @Test func aFeedWaitingForApprovalCannotStartAfterALockEvenIfTheSamePhoneReopens() async {
        let pair = EncryptionFixture.Pair()
        let session = pair.session(for: pair.alice)
        let keys = PaeoniaEncryption.inMemory()
        keys.installOffline(session, confirming: true)
        let transport = ScriptedTransport([.init(values: ["null"], ending: .stayOpen)])
        let service = LiveQueryService(transport: transport, encryption: keys, reconnects: nil)
        let stream = service.subscribe("stories:get_stories", as: Int?.self)

        keys.lock()
        keys.install(session)
        var iterator = stream.makeAsyncIterator()
        #expect(await iterator.next() == nil)
        #expect(transport.openedPaths.value.isEmpty)
    }

    /// Screens open on saved content while the server still checks the keys. Their feeds must
    /// start once it answers, because a screen subscribes only once.
    @Test(arguments: [true, false])
    func aFeedOpenedDuringTheCheckStartsOnlyWithTheServersApproval(approved: Bool) async throws {
        let pair = EncryptionFixture.Pair()
        var session = pair.session(for: pair.alice)
        session.hasReplacedKeys = true
        let keys = PaeoniaEncryption.inMemory()
        keys.installOffline(session, confirming: true)
        let transport = ScriptedTransport([.init(values: ["null"], ending: .stayOpen)])
        let service = LiveQueryService(transport: transport, encryption: keys, reconnects: nil)
        let stream = service.subscribe("stories:get_stories", as: Int?.self)
        let first = Task {
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        }
        for _ in 0..<20 { await Task.yield() }
        #expect(transport.openedPaths.value.isEmpty)

        if approved {
            // History restored by a partner arrives only with the online approval.
            session.updateHistoryRevision(grants: [UUID()])
            keys.install(session)
        } else {
            keys.stopConfirming()
        }
        let received = await first.value
        if approved {
            guard case .value? = received else {
                Issue.record("Expected the first result")
                return
            }
            #expect(transport.openedArgs.value.first?["p_reader"] != nil)
        } else {
            #expect(received == nil)
            #expect(transport.openedPaths.value.isEmpty)
        }
    }
}
