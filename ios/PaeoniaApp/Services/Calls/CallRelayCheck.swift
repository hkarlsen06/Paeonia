import Foundation
@preconcurrency import LiveKitWebRTC

/// Asks the relay for an address, which is all a call through it needs from this phone. It runs beside the call
/// and doesn't touch it.
enum CallRelayCheck {
    static let timeLimit: Duration = .seconds(5)

    static func answers(_ servers: CallIceServers) async -> Bool {
        let (candidates, continuation) = AsyncStream.makeStream(of: Void.self)
        let observer = CandidateObserver { continuation.yield() }
        let none = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
        guard let connection = CallMediaFactory.shared.peerConnection(
            with: CallMediaSession.peerConfiguration(servers: servers.throughRelayOnly), constraints: none,
            delegate: observer
        ) else { return false }
        defer { connection.close() }
        // Something to connect. Nothing is ever sent through it.
        _ = connection.addTransceiver(of: .video)
        guard let offer = try? await connection.offer(for: none),
              (try? await connection.setLocalDescription(offer)) != nil else { return false }
        let timeout = Task {
            try? await Task.sleep(for: timeLimit)
            continuation.finish()
        }
        defer { timeout.cancel() }
        // Relay only, so the first address is the relay's.
        for await _ in candidates { return true }
        return false
    }
}

private nonisolated final class CandidateObserver: NSObject, LKRTCPeerConnectionDelegate, Sendable {
    private let onCandidate: @Sendable () -> Void

    init(onCandidate: @escaping @Sendable () -> Void) {
        self.onCandidate = onCandidate
    }

    func peerConnection(_: LKRTCPeerConnection, didGenerate _: LKRTCIceCandidate) { onCandidate() }
    func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCSignalingState) {}
    func peerConnection(_: LKRTCPeerConnection, didAdd _: LKRTCMediaStream) {}
    func peerConnection(_: LKRTCPeerConnection, didRemove _: LKRTCMediaStream) {}
    func peerConnectionShouldNegotiate(_: LKRTCPeerConnection) {}
    func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCIceConnectionState) {}
    func peerConnection(_: LKRTCPeerConnection, didChange _: LKRTCIceGatheringState) {}
    func peerConnection(_: LKRTCPeerConnection, didRemove _: [LKRTCIceCandidate]) {}
    func peerConnection(_: LKRTCPeerConnection, didOpen _: LKRTCDataChannel) {}
}
