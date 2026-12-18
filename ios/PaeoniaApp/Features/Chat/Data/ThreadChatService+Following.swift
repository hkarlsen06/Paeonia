import Foundation

extension ThreadChatService {
    /// Saves each result of an open chat's live query, then yields, until the caller stops
    /// iterating. The app ends a protected subscription whenever its keys change, such as
    /// when this phone learns of another device of the partner, so an ended subscription
    /// starts again. Without that, the chat would miss every later message until it was
    /// opened again. A save refused because a purge ran ends the stream.
    nonisolated func following<Page: Sendable>(
        _ subscribe: @escaping @Sendable () -> AsyncStream<Page>,
        save: @escaping @Sendable (Page, _ purgeGeneration: Int) async -> Bool
    ) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let task = Task {
                // Read before the first result, so a purge that starts while this
                // writer is suspended makes every later save a no-op.
                let generation = await cache.purgeGeneration()
                // Subscriptions in a row that ended without a result, such as while the keys
                // are locked. Each one waits longer before the next try.
                var emptyEnds = 0
                subscribing: while !Task.isCancelled {
                    var delivered = false
                    for await page in subscribe() {
                        guard !Task.isCancelled, await save(page, generation) else { break subscribing }
                        delivered = true
                        continuation.yield()
                    }
                    emptyEnds = delivered ? 0 : emptyEnds + 1
                    guard emptyEnds > 0 else { continue }
                    do {
                        try await Task.sleep(for: LiveBackoff.standard.delay(forAttempt: emptyEnds - 1))
                    } catch {
                        break
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
