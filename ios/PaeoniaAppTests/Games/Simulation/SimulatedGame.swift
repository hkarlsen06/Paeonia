import Foundation
@testable import PaeoniaApp

/// One phone of a two-phone game simulation. Each game's phone builds its own screens and
/// drain, and shares the sync.
@MainActor
protocol SimulatedPhone: AnyObject {
    var userID: UUID { get }
    var network: SimNetwork { get }
    var pending: SimPendingStore { get }
    var drawingStore: InMemoryGameDrawingStore { get }
    var drain: PendingSyncOperationDrainStream? { get }
    var isAlive: Bool { get }
    var isForeground: Bool { get }
    var isFeedOutage: Bool { get set }
    var isFeedDelayed: Bool { get set }
    var syncTask: Task<Void, Never>? { get set }
    var syncFollowUp: Bool { get set }

    func setOnline(_ online: Bool)
    func feedTick() async
    func updateScreens()
    func reconnectRelay()
    /// Taps "Try again" on what failed to load, where the game has that button.
    func retryFailedLoads()
    func fingerprint() async -> String
}

extension SimulatedPhone {
    func retryFailedLoads() {}

    /// One sync run, like `PaeoniaSyncService.performRun`: in-flight writes go
    /// back to retrying, then the drain sends everything that waits. A request
    /// during a run asks for one more run after it.
    func sync() async {
        guard isAlive else { return }
        if let syncTask {
            syncFollowUp = true
            await syncTask.value
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            repeat {
                syncFollowUp = false
                await runSyncOnce()
            } while syncFollowUp && !Task.isCancelled && isAlive
        }
        syncTask = task
        await task.value
        if syncTask == task {
            syncTask = nil
        }
    }

    var isSyncing: Bool {
        syncTask != nil
    }

    private func runSyncOnce() async {
        guard let drain else { return }
        try? await pending.resetInFlight(ownerUserID: userID)
        let context = SyncContext(
            session: SyncSession(userID: userID),
            // A settled phone has waited out every retry delay, so the run tries all writes.
            reason: .manualRefresh,
            pendingOperationStore: pending
        )
        try? await drain.push(context: context)
    }
}

/// A two-phone game simulation: waiting for the phones to go quiet, and bringing the
/// network back so every queue can drain.
@MainActor
protocol SimulatedGame: AnyObject {
    associatedtype Phone: SimulatedPhone

    var phones: [Phone] { get }
    var relay: SimRelay { get }
    var log: SimLog { get }
    var serverVersion: Int { get }

    /// Gives the phones' tasks 2 ms to run.
    func letTasksRun() async
}

extension SimulatedGame {
    /// What the server, the relay and every phone look like, for spotting when they stopped changing.
    private func worldFingerprint(includingRelay: Bool) async -> String {
        var parts = ["\(serverVersion)"]
        if includingRelay {
            parts.append("\(relay.isIdle)")
        }
        for phone in phones {
            parts.append(await phone.fingerprint())
        }
        return parts.joined(separator: "§")
    }

    /// Lets the tasks run until nothing changes for a few rounds: the relay is
    /// idle, no request is on its way except held ones, and every phone's
    /// screen, queue and cache stay the same.
    func pump(minRounds: Int = 4, maxRounds: Int = 400) async {
        var last = ""
        var stable = 0
        for round in 0..<maxRounds {
            for phone in phones {
                phone.updateScreens()
                await phone.feedTick()
            }
            await letTasksRun()
            let fingerprint = await worldFingerprint(includingRelay: true)
            guard fingerprint == last, relay.isIdle,
                  !phones.contains(where: { $0.drawingStore.hasUnfinishedBackgroundSave })
            else {
                stable = 0
                last = fingerprint
                continue
            }
            stable += 1
            if stable >= 3, round >= minRounds { return }
        }
        log.add("pump did not settle")
    }

    /// Brings the network up and the faults down, then lets every queue drain.
    func settle() async {
        for phone in phones {
            phone.network.faultsEnabled = false
            phone.setOnline(true)
            phone.network.releaseHeld(deliverAll: true)
            phone.isFeedOutage = false
            phone.isFeedDelayed = false
        }
        relay.reapGhosts()
        relay.expireSessions()
        var last = ""
        for _ in 0..<40 {
            for phone in phones where phone.isAlive {
                phone.reconnectRelay()
            }
            for phone in phones where phone.isAlive && phone.isForeground {
                await phone.sync()
                phone.retryFailedLoads()
            }
            await pump()
            let fingerprint = await worldFingerprint(includingRelay: false)
            if fingerprint == last { break }
            last = fingerprint
        }
        for phone in phones {
            phone.network.faultsEnabled = true
        }
    }
}
