import Foundation

extension PaeoniaConvexClient {
    nonisolated static func remainingTime(
        forKind kind: String,
        since start: ContinuousClock.Instant
    ) throws -> TimeInterval {
        try Task.checkCancellation()
        let remaining = timeoutInterval(forKind: kind) - start.duration(to: .now) / .seconds(1)
        guard remaining > 0 else { throw URLError(.timedOut) }
        return remaining
    }

    // Clerk may be waiting on a shared task that outlives cancellation. A task group
    // would still have to wait for that task before it could return the timeout.
    package nonisolated static func withDeadline<Value: Sendable>(
        _ timeout: Duration,
        operation: @escaping @Sendable () async throws -> Value
    ) async throws -> Value {
        try Task.checkCancellation()
        let stream = AsyncThrowingStream<Value, Error> { continuation in
            let work = Task {
                do {
                    let result = try await operation()
                    try Task.checkCancellation()
                    continuation.yield(result)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            let timer = Task {
                try await Task.sleep(for: timeout)
                continuation.finish(throwing: URLError(.timedOut))
            }
            continuation.onTermination = { _ in
                work.cancel()
                timer.cancel()
            }
        }
        var iterator = stream.makeAsyncIterator()
        guard let result = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return result
    }
}
