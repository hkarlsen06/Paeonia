import Combine
@preconcurrency import ConvexMobile
import Foundation
import Observation

/// `LiveQueryTransport` backed by ConvexMobile.
nonisolated struct ConvexLiveTransport: LiveQueryTransport {
    let connection: LiveConvexConnection

    func updates(path: String, args: [String: String]) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        updates(path: path, args: args, isCurrent: { true })
    }

    func updates(
        path: String, args: [String: String], isCurrent: @escaping @Sendable () -> Bool
    ) -> AsyncThrowingStream<LiveTransportEvent, any Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let subscription = Subscription(continuation: continuation)
            let task = Task { @MainActor in
                guard let client = await connection.authenticatedClient() else {
                    if Task.isCancelled {
                        continuation.finish()
                    } else {
                        continuation.finish(throwing: LiveQueryError.unavailable)
                    }
                    return
                }
                // The keys that signed the query may have changed while waiting for sign-in.
                guard !Task.isCancelled, isCurrent() else {
                    continuation.finish()
                    return
                }

                guard LiveOpening.waits(path) else {
                    subscription.set(Self.attach(client: client, path: path, args: args, to: subscription))
                    await reportDrops(to: subscription, isCurrent: isCurrent)
                    return
                }
                async let drops: Void = reportDrops(to: subscription, isCurrent: isCurrent)
                await attachWhenAllowed(path: path, args: args, to: subscription, isCurrent: isCurrent)
                await drops
            }
            continuation.onTermination = { _ in
                task.cancel()
                subscription.cancel()
            }
        }
    }

    /// ConvexMobile sends every open subscription to the server again when the
    /// socket reconnects. Ending the subscription on a drop would run its query
    /// twice and make the screen wait for the retry backoff. Consumers still hear
    /// of the drop, so they can clear presence. Returns when the task is cancelled.
    @MainActor
    private func reportDrops(to subscription: Subscription, isCurrent: @Sendable () -> Bool) async {
        var isConnected = false
        for await state in Observations({ connection.connectionState }) {
            guard !Task.isCancelled else { return }
            guard isCurrent() else {
                subscription.continuation.finish()
                return
            }
            let wasConnected = isConnected
            isConnected = state == .connected
            if wasConnected, !isConnected {
                subscription.interrupt()
            } else if !wasConnected, isConnected {
                subscription.redeliverAfterInterruption()
            }
        }
    }

    /// Opens and closes a subscription that waits its turn (`LiveOpening`). The consumer's stream
    /// stays open and quiet in between. Returns when the task is cancelled or the keys changed.
    @MainActor
    private func attachWhenAllowed(
        path: String, args: [String: String], to subscription: Subscription, isCurrent: @Sendable () -> Bool
    ) async {
        connection.opening.startWaiting()
        var isAttached = false
        for await isAllowed in Observations({ connection.opening.allows(path) }) where isAllowed != isAttached {
            guard isAllowed else {
                subscription.detach()
                isAttached = false
                continue
            }
            // The app may have been away for hours, so check the sign-in and the keys again.
            guard let client = await connection.authenticatedClient(), !Task.isCancelled else { return }
            guard isCurrent() else {
                subscription.continuation.finish()
                return
            }
            // The sign-in can take a while. If the app left meanwhile, the next turn attaches.
            guard connection.opening.allows(path) else { continue }
            subscription.set(Self.attach(client: client, path: path, args: args, to: subscription))
            isAttached = true
        }
    }

    /// Subscribes and forwards results. This is `nonisolated` so the Combine
    /// closures run on ConvexMobile's own threads without a main-actor check.
    private nonisolated static func attach(
        client: ConvexClient,
        path: String,
        args: [String: String],
        to subscription: Subscription
    ) -> AnyCancellable {
        let encoded = args.mapValues { PreEncodedArgument(json: $0) as ConvexEncodable? }
        return client
            .subscribe(to: path, with: encoded, yielding: LiveJSON.self)
            // ConvexMobile sends every subscription's result again whenever any of them changes,
            // several times over. Each repeat would rewrite the store and reload every screen.
            .removeDuplicates()
            .sink(
                receiveCompletion: { completion in
                    switch completion {
                    case .finished:
                        subscription.continuation.finish()
                    case let .failure(error):
                        subscription.continuation.finish(throwing: ConvexLiveErrorMapping.map(error))
                    }
                },
                receiveValue: { json in
                    do {
                        subscription.deliver(try json.normalizedData())
                    } catch {
                        subscription.continuation.finish(
                            throwing: LiveQueryError.decoding
                        )
                    }
                }
            )
    }

    /// Holds the Combine subscription so termination can cancel it from any
    /// thread, and the latest result so it can be delivered again after a drop.
    private nonisolated final class Subscription: @unchecked Sendable {
        let continuation: AsyncThrowingStream<LiveTransportEvent, any Error>.Continuation
        private let lock = NSLock()
        private var cancellable: AnyCancellable?
        private var isCancelled = false
        private var latest: Data?
        private var isInterrupted = false

        init(continuation: AsyncThrowingStream<LiveTransportEvent, any Error>.Continuation) {
            self.continuation = continuation
        }

        /// Yields under the lock, so a fresh result and a redelivered one reach
        /// the consumer in the order they were read. A subscription that opened again
        /// often starts with the result the consumer already has, which stays here.
        func deliver(_ data: Data) {
            lock.withLock {
                guard data != latest else { return }
                latest = data
                continuation.yield(.value(data))
            }
        }

        func interrupt() {
            lock.withLock {
                isInterrupted = true
                continuation.yield(.interrupted)
            }
        }

        /// The first result after a reconnect can equal the one before the drop,
        /// and `removeDuplicates` holds it back. Consumers that cleared state on
        /// the drop get the latest result again instead.
        func redeliverAfterInterruption() {
            lock.withLock {
                guard isInterrupted else { return }
                isInterrupted = false
                if let latest {
                    continuation.yield(.value(latest))
                }
            }
        }

        func set(_ newValue: AnyCancellable) {
            lock.withLock {
                if isCancelled {
                    newValue.cancel()
                } else {
                    cancellable = newValue
                }
            }
        }

        /// Closes the subscription and keeps the consumer's stream.
        func detach() {
            lock.withLock {
                cancellable?.cancel()
                cancellable = nil
            }
        }

        func cancel() {
            lock.withLock {
                isCancelled = true
                cancellable?.cancel()
                cancellable = nil
            }
        }
    }

    /// An argument that is already JSON text.
    struct PreEncodedArgument: ConvexEncodable, Sendable {
        let json: String

        func convexEncode() throws -> String {
            json
        }
    }
}

nonisolated enum ConvexLiveErrorMapping {
    /// Turns a ConvexMobile error into the errors the HTTP client throws, so
    /// callers match on `PaeoniaConvexError.server(code:message:)` in both paths.
    static func map(_ error: ClientError) -> any Error {
        switch error {
        case let .ConvexError(data):
            // Our functions throw `ConvexError({ code, message })`.
            struct Payload: Decodable {
                let code: String?
                let message: String?
            }
            if let payload = try? JSONDecoder().decode(Payload.self, from: Data(data.utf8)) {
                return PaeoniaConvexError.server(code: payload.code, message: payload.message ?? data)
            }
            if let text = try? JSONDecoder().decode(String.self, from: Data(data.utf8)) {
                return PaeoniaConvexError.server(code: nil, message: text)
            }
            return PaeoniaConvexError.server(code: nil, message: data)
        case let .ServerError(msg):
            return PaeoniaConvexError.server(code: nil, message: msg)
        case .InternalError:
            return LiveQueryError.transport
        }
    }
}
