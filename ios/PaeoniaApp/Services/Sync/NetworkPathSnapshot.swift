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
        var listeners: [UUID: Listener] = [:]
        var monitorTask: Task<Void, Never>?
    }

    private struct Listener {
        let continuation: AsyncStream<Void>.Continuation
        let includingForeground: Bool
    }

    private let state = Mutex(State())
    private let paths: @Sendable () -> AsyncStream<NetworkPathSnapshot>

    init(paths: @escaping @Sendable () -> AsyncStream<NetworkPathSnapshot> = NetworkPathSnapshot.updates) {
        self.paths = paths
    }

    deinit { state.withLock { $0.monitorTask?.cancel() } }

    func reconnects() -> AsyncStream<Void> {
        reconnects(includingForeground: true)
    }

    /// A foreground wake-up is enough to retry a request, but says nothing about connectivity.
    func reconnects(includingForeground: Bool) -> AsyncStream<Void> {
        let id = UUID()
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            state.withLock {
                $0.listeners[id] = Listener(continuation: continuation, includingForeground: includingForeground)
            }
            startMonitorIfNeeded()
            continuation.onTermination = { [weak self] _ in
                self?.state.withLock { $0.listeners[id] = nil }
            }
        }
    }

    /// Wakes listeners when the app returns to the foreground, so sockets that backed off
    /// while suspended try again right away.
    func notifyForegrounded() {
        broadcast(foreground: true)
    }

    private func startMonitorIfNeeded() {
        state.withLock { state in
            guard state.monitorTask == nil else { return }
            state.monitorTask = Task { [weak self, paths] in
                var previous: NetworkPathSnapshot?
                for await path in paths() {
                    if path.mayHaveReconnected(since: previous) {
                        self?.broadcast()
                    }
                    previous = path
                }
            }
        }
    }

    private func broadcast(foreground: Bool = false) {
        let listeners = state.withLock { Array($0.listeners.values) }
        for listener in listeners where !foreground || listener.includingForeground {
            listener.continuation.yield(())
        }
    }
}
