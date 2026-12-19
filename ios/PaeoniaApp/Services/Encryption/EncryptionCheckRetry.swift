import Foundation

/// A check that missed the server asks again by itself, soon and then less often. The directory
/// feed speaks only when the directory changes, so after a proxy's 502 a person who had just
/// signed up stayed on "Something went wrong" until they tapped Try again.
@MainActor
final class EncryptionCheckRetry {
    static let delays: [Duration] = [.seconds(2), .seconds(5), .seconds(15), .seconds(30), .seconds(60)]

    private let delays: [Duration]
    private var attempt = 0
    private var waiting: Task<Void, Never>?

    init(delays: [Duration]) {
        self.delays = delays
    }

    /// Runs `check` after the next delay, unless one already waits or every delay was used.
    func schedule(_ check: @escaping @MainActor () async -> Void) {
        guard waiting == nil, attempt < delays.count else { return }
        let delay = delays[attempt]
        attempt += 1
        waiting = Task { [weak self] in
            guard (try? await Task.sleep(for: delay)) != nil else { return }
            self?.waiting = nil
            await check()
        }
    }

    /// A check reached the server, or the person signed out.
    func reset() {
        waiting?.cancel()
        waiting = nil
        attempt = 0
    }
}
