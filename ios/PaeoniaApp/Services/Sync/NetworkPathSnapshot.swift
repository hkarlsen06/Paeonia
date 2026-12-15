import Foundation
import Network
import Synchronization

nonisolated struct NetworkPathSnapshot: Equatable, Sendable {
    var isOnline: Bool
    var route: [String]

    /// An always-on VPN keeps its tunnel up in airplane mode, so the path can stay online
    /// the whole time and only its route changes when Wi-Fi comes back.
    func mayHaveReconnected(since previous: NetworkPathSnapshot?) -> Bool {
        guard isOnline, let previous else {
            return false
        }
        return self != previous
    }
}

nonisolated extension NetworkPathSnapshot {
    init(_ path: NWPath) {
        let usedTypes: [NWInterface.InterfaceType] = [.wifi, .cellular, .wiredEthernet, .loopback, .other]
        isOnline = path.status == .satisfied
        route = path.availableInterfaces.map { "\($0.name):\($0.type)" }
            + usedTypes.filter(path.usesInterfaceType).map { "uses:\($0)" }
            + path.gateways.map { "gateway:\($0)" }
    }

    static func updates() -> AsyncStream<NetworkPathSnapshot> {
        AsyncStream { continuation in
            let task = Task {
                for await path in NWPathMonitor() {
                    continuation.yield(NetworkPathSnapshot(path))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// Broadcasts network-path reconnects and foreground wake-ups from one shared `NWPathMonitor`,
/// so live sockets and retry loops wake immediately on tunnel exit instead of sleeping out a 30 s backoff.
nonisolated final class NetworkReconnectSignal: Sendable {
    static let shared = NetworkReconnectSignal()

    private struct State {
        var continuations: [UUID: AsyncStream<Void>.Continuation] = [:]
        var monitorTask: Task<Void, Never>?
    }

    private let state = Mutex(State())

    func reconnects() -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            startMonitorIfNeeded()
            state.withLock { $0.continuations[id] = continuation }
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { $0.continuations[id] = nil }
            }
        }
    }

    /// Wakes listeners when the app returns to the foreground, so sockets that backed off
    /// while suspended try again right away.
    func notifyForegrounded() {
        broadcast()
    }

    private func startMonitorIfNeeded() {
        let shouldStart = state.withLock { state -> Bool in
            guard state.monitorTask == nil else { return false }
            state.monitorTask = Task { [weak self] in
                var previous: NetworkPathSnapshot?
                for await path in NetworkPathSnapshot.updates() {
                    if path.mayHaveReconnected(since: previous) {
                        self?.broadcast()
                    }
                    previous = path
                }
            }
            return true
        }
        _ = shouldStart
    }

    private func broadcast() {
        let listeners = state.withLock { Array($0.continuations.values) }
        for listener in listeners {
            listener.yield(())
        }
    }
}
