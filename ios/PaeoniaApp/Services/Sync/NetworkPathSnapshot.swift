import Foundation
import Network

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
