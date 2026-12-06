@preconcurrency import ConvexMobile
import Foundation

/// A subscription that lives only while one screen reads it. The data is not
/// cached for offline use, so no `LiveFeed` or store is involved. Cancelling the
/// consuming task ends the subscription.
nonisolated enum ScreenLiveUpdates {
    /// Yields `map(row)` for every result of the query `path`. Failures are
    /// dropped. `LiveQueryService` resubscribes on its own. `args` follow
    /// `LiveQueryService.subscribe`: numbers as `Double`, optional keys left out.
    static func values<Row: Decodable & Sendable, Value: Sendable>(
        _ path: String,
        args: [String: ConvexEncodable?] = [:],
        as row: Row.Type,
        map: @escaping @Sendable (Row) -> Value
    ) -> AsyncStream<Value> {
        // Encoded here because `ConvexEncodable` values can't cross to the main actor.
        guard let encoded = try? args.mapValues({ try $0?.convexEncode() ?? "null" }) else {
            return AsyncStream { $0.finish() }
        }
        return AsyncStream(bufferingPolicy: .bufferingNewest(16)) { continuation in
            let task = Task { @MainActor in
                let live = LiveQueryService(transport: ConvexLiveTransport(connection: .shared))
                let args = encoded.mapValues { ConvexLiveTransport.PreEncodedArgument(json: $0) as ConvexEncodable? }
                for await result in live.subscribe(path, args: args, as: row) {
                    if case let .value(value) = result {
                        continuation.yield(map(value))
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
