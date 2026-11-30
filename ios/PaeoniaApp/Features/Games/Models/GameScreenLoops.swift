import Foundation

/// The background work every game screen runs while it is open: the heartbeat
/// that says this screen is open, the follow of local changes, the clock tick,
/// and the server read after the app comes back. Each game's view model owns one.
///
/// The heartbeat beats only while the game is in front (`PresenceFront`), so a game
/// under the call's screen or behind another tab says it is closed. Presence writes
/// go out one after another. A heartbeat already on its way finishes before the
/// leaving write starts, so "away" is the last word the server hears. The leaving
/// write runs in a background task, so it still goes out when the app moves to the
/// background, and it tries again while no newer write has replaced it, so a
/// dropped one does not leave this person in the game until the server times them out.
final class GameScreenLoops {
    /// How long a failed leaving write waits before each try again.
    private static let leaveRetryDelays: [Duration] = [.seconds(2), .seconds(5)]

    private let kind: GameKind
    private let gateway: any GamesGateway
    private let heartbeatInterval: Duration
    private let sleep: @Sendable (Duration) async throws -> Void
    private let front: PresenceFront
    private var frontClaim: PresenceClaim?
    private var heartbeatTask: Task<Void, Never>?
    private var observationTask: Task<Void, Never>?
    private var tickTask: Task<Void, Never>?
    private var refreshTask: Task<Void, Never>?
    /// The newest presence write. The next one waits for it.
    private var lastPresenceWrite: Task<Void, Never>?
    private let writeOrder = PresenceWriteOrder()

    init(
        kind: GameKind,
        gateway: any GamesGateway,
        heartbeatInterval: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void,
        front: PresenceFront = .shared
    ) {
        self.kind = kind
        self.gateway = gateway
        self.heartbeatInterval = heartbeatInterval
        self.sleep = sleep
        self.front = front
    }

    /// A screen that goes away without stopping must not leave loops behind.
    isolated deinit {
        frontClaim?.cancel()
        heartbeatTask?.cancel()
        observationTask?.cancel()
        tickTask?.cancel()
        refreshTask?.cancel()
    }

    // MARK: - Presence

    /// Says this screen is open now and every `heartbeatInterval` after, while the
    /// game is in front, and that it is closed while it is not.
    func beginHeartbeat() {
        frontClaim?.cancel()
        frontClaim = front.claim(.place(.game(kind))) { [weak self] isInFront in
            if isInFront {
                self?.beat()
            } else {
                self?.pause()
            }
        }
    }

    /// Stops the heartbeat and says this screen is closed.
    func endHeartbeat() {
        cancelHeartbeat()
        sayClosed()
    }

    /// Stops the heartbeat without saying anything, like an app that was killed.
    func cancelHeartbeat() {
        frontClaim?.cancel()
        frontClaim = nil
        heartbeatTask?.cancel()
        heartbeatTask = nil
    }

    private func beat() {
        heartbeatTask?.cancel()
        let interval = heartbeatInterval
        let sleep = sleep
        heartbeatTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let write = self?.enqueuePresence(true) else { return }
                await write.value
                if let kind = self?.kind {
                    await DeliveredNotifications.clearGame(kind)
                }
                try? await sleep(interval)
            }
        }
    }

    /// The game went out of front with the screen still open.
    private func pause() {
        guard heartbeatTask != nil else { return }
        heartbeatTask?.cancel()
        heartbeatTask = nil
        sayClosed()
    }

    private func sayClosed() {
        let background = BackgroundTaskToken(name: "Game presence")
        let write = enqueuePresence(false)
        Task {
            await write.value
            background.end()
        }
    }

    private func enqueuePresence(_ isPresent: Bool) -> Task<Void, Never> {
        let previous = lastPresenceWrite
        let gateway = gateway
        let kind = kind
        let sleep = sleep
        let order = writeOrder
        let number = order.next()
        let write = Task {
            await previous?.value
            var retryDelays = isPresent ? [] : Self.leaveRetryDelays
            while true {
                do {
                    try await gateway.setPresence(kind, isPresent: isPresent)
                    return
                } catch {
                    guard !retryDelays.isEmpty, order.isNewest(number) else { return }
                    try? await sleep(retryDelays.removeFirst())
                    guard order.isNewest(number) else { return }
                }
            }
        }
        lastPresenceWrite = write
        return write
    }

    // MARK: - Following the app's data

    /// Runs `reload` after each change to the games data or the pending writes
    /// that belongs to the current person.
    func beginObserving(
        currentUserID: @escaping @MainActor () -> UUID?,
        reload: @escaping @MainActor () async -> Void
    ) {
        observationTask?.cancel()
        observationTask = Task {
            for await change in LocalStoreChanges.changes(in: .games, .pendingOperations) {
                guard !Task.isCancelled else { return }
                guard change.ownerUserID == nil || change.ownerUserID == currentUserID() else { continue }
                await reload()
            }
        }
    }

    /// Runs `tick` every `interval`, so what follows the clock stays current.
    func beginTicking(every interval: Duration, _ tick: @escaping @MainActor () -> Void) {
        tickTask?.cancel()
        let sleep = sleep
        tickTask = Task {
            while !Task.isCancelled {
                try? await sleep(interval)
                guard !Task.isCancelled else { return }
                tick()
            }
        }
    }

    /// Reads the server in the background, replacing a read still on its way.
    func refresh(_ read: @escaping @MainActor () async -> Void) {
        refreshTask?.cancel()
        refreshTask = Task { await read() }
    }

    /// Stops following the data and the clock, and any background read. The
    /// heartbeat has its own end.
    func cancelFollowing() {
        observationTask?.cancel()
        observationTask = nil
        tickTask?.cancel()
        tickTask = nil
        refreshTask?.cancel()
        refreshTask = nil
    }
}

/// Numbers the presence writes, so a leaving write that failed tries again only while no newer write
/// has replaced it. The write's task holds it, so it outlives a screen that closed.
private final class PresenceWriteOrder {
    private var newest = 0

    func next() -> Int {
        newest += 1
        return newest
    }

    func isNewest(_ number: Int) -> Bool {
        number == newest
    }
}
