import Foundation
import Testing
@preconcurrency import LiveKitWebRTC

/// The runner provides an ephemeral port and password. It cannot select a host or a network path.
enum LocalTurn {
    static func servers() throws -> CallIceServers {
        let environment = ProcessInfo.processInfo.environment
        let port = try #require(UInt16(environment["PAEONIA_FIXTURE_PORT"] ?? ""))
        let password = try #require(environment["PAEONIA_FIXTURE_PASSWORD"])
        let server: [String: Any] = [
            "urls": ["turn:127.0.0.1:\(port)?transport=udp"], "username": "fixture", "credential": password,
        ]
        let data = try JSONSerialization.data(withJSONObject: ["ice_servers": [server], "relay_only": true])
        return try JSONDecoder().decode(CallIceServers.self, from: data)
    }

    // As in CallStatsLog, a partner that replies before its description arrives can first show as
    // peer-reflexive. Wait for the classification, then require relay at both ends of the selected path.
    static func selectedPath(_ connection: LKRTCPeerConnection) async throws -> CallStatsSample {
        var stats = await CallStatsSample.read(connection)
        let deadline = ContinuousClock.now + .seconds(3)
        while stats.remoteCandidateType == "prflx" && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(100))
            stats = await CallStatsSample.read(connection)
        }
        try #require(stats.mediaPath == .turn)
        try #require(stats.localCandidateType == "relay")
        try #require(stats.remoteCandidateType == "relay")
        return stats
    }
}
