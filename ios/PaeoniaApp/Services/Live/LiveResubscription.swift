import Foundation

/// Decides when a feed that follows one subscription after another opens the next.
///
/// `LiveQueryService` retries a failing subscription by itself, so a stream that finishes on its own
/// means the server refused for missing access, the keys changed, or the query can't run now (reading
/// offline, arguments that don't encode). Such a stream finishes again at once, so a feed that
/// subscribed again right away would spin. After a partner deleted their account, the badge and daily
/// feeds asked every 20 to 50 ms.
nonisolated struct LiveResubscription {
    /// Why one subscription stopped.
    enum End: Sendable, Equatable {
        /// The feed let it go to subscribe again now, such as when its day ended.
        case renew
        /// The stream finished on its own. `receivedValue` when it sent a result first.
        case finished(receivedValue: Bool)
    }

    private let encryption: PaeoniaEncryption
    private let backoff: LiveBackoff
    private let sleep: @Sendable (Duration) async throws -> Void
    private var generation: UInt64
    private var failures = 0

    init(
        live: LiveQueryService,
        backoff: LiveBackoff = .standard,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) {
        encryption = live.encryption
        self.backoff = backoff
        self.sleep = sleep
        generation = live.encryption.accessGeneration
    }

    /// Call just before each subscription opens.
    mutating func opening() {
        generation = encryption.accessGeneration
    }

    /// Waits until the next subscription may open, or returns false when the feed should return from
    /// `run` instead.
    ///
    /// - A renewal opens the next one at once.
    /// - A stream that ended because the keys changed since it opened reopens at once under the new keys.
    /// - Any other end waits 1 s doubling to 30 s. A stream that sent a result starts again from 1 s.
    ///   That includes a refusal: right after pairing the server refuses until both phones have the
    ///   couple's keys, and the session that would restart the feed stays the same.
    mutating func shouldSubscribeAgain(after end: End) async -> Bool {
        switch end {
        case .renew:
            failures = 0
        case let .finished(receivedValue):
            if receivedValue {
                failures = 0
            }
            guard encryption.accessGeneration == generation else { break }
            let delay = backoff.delay(forAttempt: failures)
            failures += 1
            guard (try? await sleep(delay)) != nil else { return false }
        }
        return !Task.isCancelled
    }
}
