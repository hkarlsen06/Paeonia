import Foundation

// What makes a seed play the same game every time: one queue for every job, timers
// that fire in the driver's time, and IDs drawn from the seed.

/// Runs every Swift job on the main queue, one at a time and in the order they were asked
/// for. The stores are actors, and their jobs otherwise race on the thread pool.
/// It uses the Swift runtime's hook for jobs without an executor, which is process-wide,
/// so run nothing else beside it.
nonisolated enum SimSerialExecutor {
    private typealias Original = @convention(thin) (UnownedJob) -> Void
    private typealias Hook = @convention(thin) (UnownedJob, Original) -> Void

    nonisolated(unsafe) private static let slot = dlsym(dlopen(nil, 0), "swift_task_enqueueGlobal_hook")?
        .assumingMemoryBound(to: Hook?.self)

    /// Returns false when this runtime has no hook, so a seed would not replay.
    static func install() -> Bool {
        guard let slot else { return false }
        slot.pointee = { job, _ in MainActor.shared.enqueue(job) }
        return true
    }

    static func remove() {
        slot?.pointee = nil
    }
}

/// The short waits of the phones and the relay. In a replayable run they end when the driver
/// pumps, in the order they are due. In a scripted run they are real.
@MainActor
final class SimTimers {
    private struct Waiter {
        let id: Int
        let due: Duration
        let continuation: CheckedContinuation<Void, any Error>
    }

    /// Turns every other job gets in one pump round. The pump reads the phones after them,
    /// so a chain of jobs longer than three rounds would look settled too early.
    private static let turnsPerRound = 60

    private let isReplayable: Bool
    private var now: Duration = .zero
    private var waiters: [Waiter] = []
    private var lastID = 0

    init(isReplayable: Bool) {
        self.isReplayable = isReplayable
    }

    func sleep(for duration: Duration) async throws {
        guard isReplayable else {
            try await Task.sleep(for: duration)
            return
        }
        lastID += 1
        let id = lastID
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append(Waiter(id: id, due: now + duration, continuation: continuation))
                }
            }
        } onCancel: {
            Task { @MainActor in self.cancel([id]) }
        }
    }

    /// Moves the time on, ends the waits that are due and gives every job its turns.
    func advance(by duration: Duration) async {
        guard isReplayable else {
            try? await Task.sleep(for: duration)
            return
        }
        now += duration
        let due = waiters.filter { $0.due <= now }.sorted { ($0.due, $0.id) < ($1.due, $1.id) }
        waiters.removeAll { $0.due <= now }
        for waiter in due {
            waiter.continuation.resume()
        }
        for _ in 0..<Self.turnsPerRound {
            await Task.yield()
        }
    }

    func cancelAll() {
        cancel(Set(waiters.map(\.id)))
    }

    private func cancel(_ ids: Set<Int>) {
        let cancelled = waiters.filter { ids.contains($0.id) }
        waiters.removeAll { ids.contains($0.id) }
        for waiter in cancelled {
            waiter.continuation.resume(throwing: CancellationError())
        }
    }
}

/// IDs drawn from the seed. Tiles and hints are shuffled with the round's ID.
nonisolated final class SimIDs: @unchecked Sendable {
    private let lock = NSLock()
    private var random: SimRandom

    init(random: SimRandom) {
        self.random = random
    }

    func next() -> UUID {
        lock.withLock {
            var bytes = withUnsafeBytes(of: (random.next(), random.next())) { Array($0) }
            bytes[6] = bytes[6] & 0x0F | 0x40
            bytes[8] = bytes[8] & 0x3F | 0x80
            return bytes.withUnsafeBytes { UUID(uuid: $0.loadUnaligned(as: uuid_t.self)) }
        }
    }
}
