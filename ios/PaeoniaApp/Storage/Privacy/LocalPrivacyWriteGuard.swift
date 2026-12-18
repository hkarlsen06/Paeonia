import Foundation
import Synchronization

/// Opt-in protection for private metadata saves whose editor can outlive sign-out or relationship removal.
/// A purge refuses every write whose token predates it, and starts only after the writes that
/// already passed their check have finished.
///
/// No lock is held while a write body runs. A body can save SwiftData, take the widget file lock
/// that the widget extension shares, or wait on a lock of its own, so `token`, `isCurrent` and other
/// writes never wait for one. A phone once froze when the main thread's `token` waited behind a
/// body that waited for the widget file lock, whose holder was waiting in `isCurrent`.
nonisolated final class LocalPrivacyWriteGuard: Sendable {
    static let shared = LocalPrivacyWriteGuard()

    nonisolated struct Token: Equatable, Sendable {
        fileprivate let ownerUserID: UUID
        fileprivate let generation: Int
    }

    nonisolated enum WriteError: Error { case purged }

    private struct Owner {
        var generation = 0
        /// Bodies that are running, by the generation they were checked against.
        var running: [Int: Int] = [:]
        /// Purges that wait for every body checked against an earlier generation than theirs.
        var purges: [(generation: Int, started: CheckedContinuation<Void, Never>)] = []
    }

    /// Held only to read or change these numbers, never while a body runs.
    private let owners = Mutex<[UUID: Owner]>([:])

    func token(ownerUserID: UUID) -> Token {
        owners.withLock { Token(ownerUserID: ownerUserID, generation: $0[ownerUserID]?.generation ?? 0) }
    }

    func isCurrent(_ token: Token) -> Bool {
        owners.withLock { ($0[token.ownerUserID]?.generation ?? 0) == token.generation }
    }

    /// Refuses every earlier token from now on. Bodies that passed their check may still be
    /// running. A purge calls `startPurge`, which also waits for them.
    func invalidate(ownerUserID: UUID) {
        _ = advance(ownerUserID)
    }

    /// The start of a purge. Refuses every earlier token, then returns once each body that
    /// passed its check with one has finished, so none of them lands after the purge begins.
    func startPurge(ownerUserID: UUID) async {
        let generation = advance(ownerUserID)
        await withCheckedContinuation { (started: CheckedContinuation<Void, Never>) in
            let waits = owners.withLock { owners in
                guard owners[ownerUserID]?.running.keys.contains(where: { $0 < generation }) == true else {
                    return false
                }
                owners[ownerUserID]?.purges.append((generation, started))
                return true
            }
            if !waits { started.resume() }
        }
    }

    func write<Value>(ownerUserID: UUID, token: Token?, _ body: () throws -> Value) throws -> Value {
        // Other outbox operations keep their existing behavior.
        guard let token else { return try body() }
        try begin(ownerUserID: ownerUserID, token: token)
        defer { finish(ownerUserID: ownerUserID, generation: token.generation) }
        return try body()
    }

    private func advance(_ ownerUserID: UUID) -> Int {
        owners.withLock { owners in
            owners[ownerUserID, default: Owner()].generation += 1
            return owners[ownerUserID, default: Owner()].generation
        }
    }

    private func begin(ownerUserID: UUID, token: Token) throws {
        let admitted = owners.withLock { owners in
            guard token.ownerUserID == ownerUserID,
                  (owners[ownerUserID]?.generation ?? 0) == token.generation else { return false }
            owners[ownerUserID, default: Owner()].running[token.generation, default: 0] += 1
            return true
        }
        guard admitted else { throw WriteError.purged }
    }

    private func finish(ownerUserID: UUID, generation: Int) {
        let started: [CheckedContinuation<Void, Never>] = owners.withLock { owners in
            guard var owner = owners[ownerUserID] else { return [] }
            let left = (owner.running[generation] ?? 1) - 1
            owner.running[generation] = left > 0 ? left : nil
            let oldest = owner.running.keys.min()
            let ready = owner.purges.filter { purge in oldest.map { $0 >= purge.generation } ?? true }
            owner.purges.removeAll { purge in oldest.map { $0 >= purge.generation } ?? true }
            owners[ownerUserID] = owner
            return ready.map(\.started)
        }
        for purge in started { purge.resume() }
    }
}
