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
        /// See `ownWorkToken`.
        fileprivate var isForOwnWork = false
    }

    nonisolated enum WriteError: Error { case purged }

    private struct Owner {
        var generation = 0
        /// The generation of the latest purge that also deleted what the person made.
        var ownWorkGeneration = 0
        /// Bodies that are running, by the generation they were checked against.
        var running: [Int: Int] = [:]
        /// Purges that wait for every body checked against an earlier generation than theirs.
        var purges: [(generation: Int, started: CheckedContinuation<Void, Never>)] = []

        func admits(_ token: Token) -> Bool {
            token.isForOwnWork ? ownWorkGeneration <= token.generation : generation == token.generation
        }
    }

    /// Held only to read or change these numbers, never while a body runs.
    private let owners = Mutex<[UUID: Owner]>([:])

    func token(ownerUserID: UUID) -> Token {
        owners.withLock { Token(ownerUserID: ownerUserID, generation: $0[ownerUserID]?.generation ?? 0) }
    }

    /// For something the person makes, from when they begin until it is saved. Only a purge that
    /// deletes their own work refuses it, as after a breakup or a sign-out. A lapsed subscription
    /// hides what was downloaded and keeps what they made, so it doesn't.
    func ownWorkToken(ownerUserID: UUID) -> Token {
        var token = self.token(ownerUserID: ownerUserID)
        token.isForOwnWork = true
        return token
    }

    func isCurrent(_ token: Token) -> Bool {
        owners.withLock { ($0[token.ownerUserID] ?? Owner()).admits(token) }
    }

    /// Refuses every earlier token from now on. Bodies that passed their check may still be
    /// running. A purge calls `startPurge`, which also waits for them.
    func invalidate(ownerUserID: UUID) {
        _ = advance(ownerUserID, keepsOwnWork: false)
    }

    /// The start of a purge. Refuses every earlier token, except those for the person's own work
    /// when the purge keeps that, then returns once each body that passed its check with an
    /// earlier one has finished, so none of them lands after the purge begins.
    func startPurge(ownerUserID: UUID, keepsOwnWork: Bool = false) async {
        let generation = advance(ownerUserID, keepsOwnWork: keepsOwnWork)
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
        let generation = try begin(ownerUserID: ownerUserID, token: token)
        defer { finish(ownerUserID: ownerUserID, generation: generation) }
        return try body()
    }

    private func advance(_ ownerUserID: UUID, keepsOwnWork: Bool) -> Int {
        owners.withLock { owners in
            var owner = owners[ownerUserID] ?? Owner()
            owner.generation += 1
            if !keepsOwnWork { owner.ownWorkGeneration = owner.generation }
            owners[ownerUserID] = owner
            return owner.generation
        }
    }

    /// The generation the body runs in. That can be a later one than the token's, for the person's
    /// own work, and the next purge waits for the body either way.
    private func begin(ownerUserID: UUID, token: Token) throws -> Int {
        let generation: Int? = owners.withLock { owners in
            var owner = owners[ownerUserID] ?? Owner()
            guard token.ownerUserID == ownerUserID, owner.admits(token) else { return nil }
            owner.running[owner.generation, default: 0] += 1
            owners[ownerUserID] = owner
            return owner.generation
        }
        guard let generation else { throw WriteError.purged }
        return generation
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
