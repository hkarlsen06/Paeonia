@preconcurrency import ConvexMobile
import Foundation
import os
import Synchronization

/// One item from a live subscription.
nonisolated enum LiveResult<Value: Sendable>: Sendable {
    /// The query ran and returned a new result. The first value is the current
    /// result, and later values arrive whenever the data changes on the server.
    case value(Value)
    /// The socket dropped, the subscription failed, or one update could not be
    /// read. The service keeps the subscription or schedules a new one, so
    /// consumers log or surface this and keep iterating.
    case failure(any Error)
}

nonisolated enum LiveQueryError: Error, Equatable, Sendable {
    /// No live client exists: the build has no Convex URL or Clerk key.
    case unavailable
    /// The socket dropped. The subscription stays open, and the latest result
    /// arrives again once the socket is back.
    case interrupted
    /// The socket layer failed (not a function error).
    case transport
    /// The subscription ended without an error.
    case ended
    /// A result arrived but did not decode into the requested type.
    case decoding
    /// An argument could not be encoded.
    case invalidArguments

    /// Keep transport and decoding error bodies out of the device log.
    var logDescription: String {
        switch self {
        case .unavailable: "unavailable"
        case .interrupted: "interrupted"
        case .transport: "transport"
        case .ended: "ended"
        case .decoding: "decoding"
        case .invalidArguments: "invalidArguments"
        }
    }
}

/// What one raw subscription delivers.
nonisolated enum LiveTransportEvent: Sendable, Equatable {
    /// A result as normalized JSON text (see `LiveJSON`).
    case value(Data)
    /// The socket dropped. The subscription stays registered and resumes by
    /// itself when the socket reconnects.
    case interrupted
}

/// Opens one raw subscription. The production implementation wraps ConvexMobile.
/// Tests substitute a scripted transport.
nonisolated protocol LiveQueryTransport: Sendable {
    /// `args` holds each argument already encoded as a JSON fragment. The stream
    /// throws when the subscription fails and stops delivering when cancelled.
    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error>

    /// A transport that waits for sign-in must recheck the reader before attaching.
    func updates(
        path: String, args: [String: String], isCurrent: @escaping @Sendable () -> Bool
    ) -> AsyncThrowingStream<LiveTransportEvent, any Error>
}

nonisolated extension LiveQueryTransport {
    func updates(
        path: String, args: [String: String], isCurrent: @escaping @Sendable () -> Bool
    ) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        guard isCurrent() else { return AsyncThrowingStream { $0.finish() } }
        return updates(path: path, args: args)
    }
}

/// Delay between resubscribe attempts: doubles from `base` up to `cap`.
nonisolated struct LiveBackoff: Sendable {
    var base: Duration
    var cap: Duration

    static let standard = LiveBackoff(base: .seconds(1), cap: .seconds(30))

    func delay(forAttempt attempt: Int) -> Duration {
        var delay = base
        for _ in 0..<max(0, min(attempt, 16)) where delay < cap {
            delay *= 2
        }
        return min(delay, cap)
    }
}

/// Subscribes to Convex queries and hands feature code plain `AsyncStream`s.
///
/// Results decode with `PaeoniaConvexClient.decoder`, so the same snake_case
/// `Remote*` DTOs that decode HTTP responses decode live results.
nonisolated final class LiveQueryService: Sendable {
    let encryption: PaeoniaEncryption
    private let transport: any LiveQueryTransport
    private let backoff: LiveBackoff
    private let sleep: @Sendable (Duration) async throws -> Void
    /// Scales each backoff delay, so phones that dropped together do not resubscribe together.
    private let jitter: @Sendable () -> Double
    /// Wakes a waiting retry immediately when the network path changes or the app foregrounds.
    private let reconnects: (@Sendable () -> AsyncStream<Void>)?

    private static let logger = Logger(subsystem: "no.paeonia.app", category: "Live")

    init(
        transport: any LiveQueryTransport,
        encryption: PaeoniaEncryption = .shared,
        backoff: LiveBackoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        jitter: @escaping @Sendable () -> Double = { .random(in: 0.5...1) },
        reconnects: (@Sendable () -> AsyncStream<Void>)? = NetworkReconnectSignal.shared.reconnects
    ) {
        self.encryption = encryption
        self.transport = transport
        self.backoff = backoff
        self.sleep = sleep
        self.jitter = jitter
        self.reconnects = reconnects
    }

    /// The backend refused the call because the couple has no access. A retry
    /// cannot fix it. The feeds start again with the new session when access returns.
    static func isPermanentRefusal(_ error: any Error) -> Bool {
        guard case .server(code: PaeoniaConvexError.accessDeniedCode, _)? = error as? PaeoniaConvexError else {
            return false
        }
        return true
    }

    /// Subscribes to the query `path` (for example `"location:get_partner_location_visibility"`).
    ///
    /// - The stream yields `.value` for every result, starting with the current one.
    /// - A dropped socket yields `.failure(LiveQueryError.interrupted)` and keeps
    ///   the subscription, with no backoff. ConvexMobile sends it to the server
    ///   again on reconnect.
    /// - A failure yields `.failure`, waits with capped exponential backoff
    ///   (1 s doubling to 30 s, scaled by a random 0.5 to 1, reset by the next
    ///   value), and subscribes again. Function errors surface as
    ///   `PaeoniaConvexError.server(code:message:)`. A refusal for missing access
    ///   (`42501`) yields `.failure` once and finishes the stream.
    /// - A result that does not decode yields `.failure(LiveQueryError.decoding)`
    ///   and keeps the subscription open for the next result.
    /// - Dropping or cancelling the stream cancels the upstream subscription.
    ///   A lock, new installation or relationship key ends a protected feed.
    ///
    /// Pass numbers as `Double` (an `Int` encodes as a Convex int64 and fails a
    /// `v.number()` validator) and omit optional keys instead of passing `nil`.
    func subscribe<Value: Decodable & Sendable>(
        _ path: String,
        args: [String: ConvexEncodable?] = [:],
        as type: Value.Type = Value.self
    ) -> AsyncStream<LiveResult<Value>> {
        guard let encoded = try? args.mapValues({ try $0?.convexEncode() ?? "null" }) else {
            return Self.invalidArguments()
        }
        guard let check = encryption.pendingConfirmation, !ContentWire.availableDuringOfflineRead(path) else {
            return open(path, args: encoded, as: type)
        }
        // This device's saved keys are open and the server still checks them. Open after the answer.
        let opened = Mutex<AsyncStream<LiveResult<Value>>?>(nil)
        return AsyncStream(unfolding: { [self] in
            if opened.withLock({ $0 == nil }) {
                guard let generation = try? await encryption.confirmedGeneration(for: check),
                      !Task.isCancelled else { return nil }
                let stream = open(path, args: encoded, as: type, generation: generation)
                opened.withLock { $0 = stream }
            }
            guard let stream = opened.withLock({ $0 }) else { return nil }
            var iterator = stream.makeAsyncIterator()
            return await iterator.next()
        }, onCancel: { opened.withLock { $0 = nil } })
    }

    private static func invalidArguments<Value>() -> AsyncStream<LiveResult<Value>> {
        AsyncStream { continuation in
            continuation.yield(.failure(LiveQueryError.invalidArguments))
            continuation.finish()
        }
    }

    private func open<Value: Decodable & Sendable>(
        _ path: String, args: [String: String], as type: Value.Type, generation: UInt64? = nil
    ) -> AsyncStream<LiveResult<Value>> {
        let isCurrent = accessCheck(for: path, generation: generation)
        guard !encryption.isOffline || ContentWire.availableDuringOfflineRead(path) else {
            return AsyncStream { $0.finish() }
        }
        guard let encodedArgs = try? signedArguments(args, for: path) else { return Self.invalidArguments() }

        // Only wire data waits in the buffer. A decoded result must never
        // outlive the account or relationship that started the subscription.
        let (wire, continuation) = AsyncStream<LiveResult<Data>>.makeStream(bufferingPolicy: .bufferingNewest(16))
        let task = Task {
            await run(path: path, args: encodedArgs, isCurrent: isCurrent, continuation: continuation)
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return AsyncStream(unfolding: { [self] in
            guard isCurrent() else {
                task.cancel()
                return nil
            }
            var iterator = wire.makeAsyncIterator()
            guard let frame = await iterator.next(), !Task.isCancelled else { return nil }
            guard isCurrent() else {
                task.cancel()
                return nil
            }
            switch frame {
            case .failure(let error): return .failure(error)
            case .value(let data):
                let result: LiveResult<Value> = self.result(decoding: data, path: path)
                guard isCurrent() else {
                    task.cancel()
                    return nil
                }
                return result
            }
        }, onCancel: { task.cancel() })
    }

    private func accessCheck(for path: String, generation checked: UInt64?) -> @Sendable () -> Bool {
        let generation = checked ?? (ContentWire.handles(path) ? encryption.accessGeneration : nil)
        return { [encryption] in generation == nil || generation == encryption.accessGeneration }
    }

    private func signedArguments(_ args: [String: String], for path: String) throws -> [String: String] {
        var encoded = args
        if let reader = try encryption.readerProof(for: path) {
            encoded["p_reader"] = try reader.convexEncode()
        }
        return encoded
    }

    private func run(
        path: String,
        args: [String: String],
        isCurrent: @escaping @Sendable () -> Bool,
        continuation: AsyncStream<LiveResult<Data>>.Continuation
    ) async {
        var attempt = 0
        // Reconnecting must never replay a previous session's reader proof.
        while !Task.isCancelled, isCurrent() {
            let failure = await forward(
                path: path, args: args, isCurrent: isCurrent, to: continuation, attempt: &attempt
            )
            guard !Task.isCancelled, isCurrent() else {
                return
            }
            continuation.yield(.failure(failure))
            if Self.isPermanentRefusal(failure) {
                Self.logger.notice("\(path, privacy: .public) stopped: access refused")
                return
            }
            let delay = backoff.delay(forAttempt: attempt) * jitter()
            Self.logFailure(failure, path: path, attempt: attempt + 1, delay: delay)
            do {
                let wokenByReconnect = try await waitForRetry(delay: delay)
                attempt = wokenByReconnect ? 0 : attempt + 1
            } catch {
                return
            }
        }
    }

    /// Waits out `delay` or returns `true` right away if the network reconnects first.
    private func waitForRetry(delay: Duration) async throws -> Bool {
        guard let reconnects else {
            try await sleep(delay)
            return false
        }
        let sleep = self.sleep
        return try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
                try await sleep(delay)
                return false
            }
            group.addTask {
                for await _ in reconnects() {
                    return true
                }
                try await Task.sleep(for: .seconds(86_400))
                return false
            }
            defer { group.cancelAll() }
            return try await group.next() ?? false
        }
    }

    /// Forwards one subscription until it ends, and returns why it ended. A
    /// value resets `attempt`.
    private func forward(
        path: String,
        args: [String: String],
        isCurrent: @escaping @Sendable () -> Bool,
        to continuation: AsyncStream<LiveResult<Data>>.Continuation,
        attempt: inout Int
    ) async -> any Error {
        do {
            for try await event in transport.updates(path: path, args: args, isCurrent: isCurrent) {
                guard isCurrent() else { return LiveQueryError.ended }
                switch event {
                case .interrupted:
                    continuation.yield(.failure(LiveQueryError.interrupted))
                case let .value(data):
                    if attempt > 0 {
                        Self.logRecovery(path: path, failures: attempt)
                    }
                    attempt = 0
                    continuation.yield(.value(data))
                }
            }
            return LiveQueryError.ended
        } catch {
            return error
        }
    }

    private func result<Value: Decodable & Sendable>(decoding data: Data, path: String) -> LiveResult<Value> {
        do {
            let open = try ContentWire.live(data, path: path, encryption: encryption)
            return .value(try PaeoniaConvexClient.decoder.decode(Value.self, from: open))
        } catch {
            Self.logger.error("\(path, privacy: .public) decoding")
            return .failure(LiveQueryError.decoding)
        }
    }

    private static func logRecovery(path: String, failures: Int) {
        logger.notice("\(path, privacy: .public) recovered after \(failures, privacy: .public) failures")
    }

    private static func logFailure(_ error: any Error, path: String, attempt: Int, delay: Duration) {
        let description = (error as? LiveQueryError)?.logDescription ?? error.logDescription
        logger.error("""
            \(path, privacy: .public) failed, attempt \(attempt, privacy: .public), \
            retry in \(delay / .seconds(1), format: .fixed(precision: 1), privacy: .public) s: \
            \(description, privacy: .public)
            """)
    }
}
