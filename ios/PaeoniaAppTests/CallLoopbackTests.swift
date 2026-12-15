import Foundation
@preconcurrency import LiveKitWebRTC
import Testing
@testable import PaeoniaApp

/// Exercise DTLS-SRTP between WebRTC stacks, without CallKit, push or capture hardware.
@Suite(.serialized)
@MainActor
struct CallLoopbackTests {
    @Test
    func approvedPeersExchangeAudioAndVideoThroughSealedSignaling() async throws {
        let room = try CallLoopbackRoom()
        defer { room.close() }
        try await waitFor("loopback WebSocket listener") { room.ticket != nil }
        let ticket = try #require(room.ticket)
        let keys = try EncryptionFixture.makePair()
        let call = UUID()
        LKRTCInitializeSSL()
        let alice = try Peer(call: call, ticket: ticket, role: .offerer, keys: keys.alice)
        defer { alice.close() }
        let bob = try Peer(call: call, ticket: ticket, role: .answerer, keys: keys.bob)
        defer { bob.close() }

        alice.relay.start()
        bob.relay.start()
        try await waitFor("call relay presence") { alice.relay.isPartnerPresent && bob.relay.isPartnerPresent }
        try alice.attachTracks()
        try await alice.negotiate(with: bob, number: 1)
        try bob.attachTracks()
        try await bob.negotiate(with: alice, number: 1)
        try alice.watchVideo()
        try bob.watchVideo()
        try await verifyMedia(alice, bob, restart: false)
        #expect(room.forwarded == alice.sent + bob.sent && !room.failed)

        alice.connection.restartIce()
        try await alice.negotiate(with: bob, number: 2)
        try await bob.negotiate(with: alice, number: 2)
        try await verifyMedia(alice, bob, restart: true)
        #expect(room.forwarded == alice.sent + bob.sent && !room.failed)
    }

    @Test
    func secondDeviceAnswersThenHandsOffToFirst() async throws {
        let room = try CallLoopbackRoom(answerers: 2)
        defer { room.close() }
        try await waitFor("loopback WebSocket listener") { room.ticket != nil }
        let ticket = try #require(room.ticket)
        let keys = EncryptionFixture.twoDevices()
        let call = UUID()
        LKRTCInitializeSSL()
        let alice = try Peer(call: call, ticket: ticket, role: .offerer, keys: keys.alice)
        defer { alice.close() }
        let first = try Peer(call: call, ticket: ticket, role: .answerer, keys: keys.bob)
        defer { first.close() }
        let second = try Peer(call: call, ticket: ticket, role: .answerer, keys: keys.bobOther)
        defer { second.close() }

        try await ringBoth(alice, first, second, in: room)
        // Only the second phone takes Answer with Video after the server accepts it at version 2.
        second.relay.devicesVersion = 2
        try second.attachTracks()
        try await second.negotiate(with: alice, number: 1)
        try alice.watchVideo()
        try second.watchVideo()
        try await verifyMedia(alice, second, restart: false)
        let previous = try #require(alice.remoteFingerprint)
        let caller = try #require(second.remoteFingerprint)
        let quiet = await CallStatsSample.read(first.connection)
        #expect(first.connection.signalingState == .haveRemoteOffer && first.connection.localDescription == nil)
        #expect(first.sent == 0 && quiet.audio.bytesSent == 0 && quiet.video[.camera(.first)].sent.bytesSent == 0)

        try await moveCall(alice, from: second, to: first, in: room)
        try alice.attachTracks()
        try await alice.negotiate(with: first, number: 2)
        try first.attachTracks()
        try await first.negotiate(with: alice, number: 2)
        try alice.watchVideo()
        try first.watchVideo()
        try await verifyMedia(alice, first, restart: true)
        #expect(alice.remoteFingerprint != previous)
        #expect(first.remoteFingerprint != caller)
        #expect(room.forwarded == alice.sent + first.sent + second.sent && !room.failed)
    }

    private func ringBoth(_ alice: Peer, _ first: Peer, _ second: Peer, in room: CallLoopbackRoom) async throws {
        alice.relay.devicesVersion = 1
        alice.relay.start()
        try await waitFor("caller joining first") { room.connectedDevices == 1 }
        first.relay.devicesVersion = 0
        second.relay.devicesVersion = 0
        first.relay.start()
        second.relay.start()
        try await waitFor("both ringing phones") {
            alice.relay.isPartnerPresent && first.relay.isPartnerPresent && second.relay.isPartnerPresent
        }
        try alice.attachTracks()
        try await alice.negotiate(with: first, second, number: 1)
        try #require(first.connection.signalingState == .haveRemoteOffer)
        try #require(second.connection.signalingState == .haveRemoteOffer)
    }

    private func moveCall(_ alice: Peer, from old: Peer, to next: Peer, in room: CallLoopbackRoom) async throws {
        // The unanswered phone leaves, then its person rejoins with video at the higher server version.
        next.relay.stop()
        try await waitFor("ringing socket to leave") { room.connectedDevices == 2 }
        try next.replaceConnection()
        next.relay.devicesVersion = 3
        next.relay.start()
        try await waitFor("new answering socket") { next.relay.isPartnerPresent }
        let before = alice.arrivals.count
        next.send(.restart)
        try await waitFor("restart from the new phone") { alice.arrivals.count > before }

        // The previous device has not heard of the move yet. The heart on the same ordered
        // receiver socket proves the late mute has already passed through the caller's inbox.
        let forwarded = room.forwarded
        old.send(.muted(true))
        try await waitFor("late mute on the wire") { room.forwarded > forwarded }
        next.send(.heart)
        try await waitFor("heart from the new phone") { alice.arrivals.last?.message == .heart }
        let expected = [CallSignal.Message.restart, .heart].map {
            CallSignal(callID: alice.relay.callID, devicesVersion: 3, message: $0)
        }
        try #require(Array(alice.arrivals.dropFirst(before)) == expected)
        old.relay.stop()
        old.connection.close()
        try await waitFor("old answering socket to leave") { room.connectedDevices == 2 }
        alice.relay.devicesVersion = 3
        try alice.replaceConnection()
    }

    private func verifyMedia(_ alice: Peer, _ bob: Peer, restart: Bool) async throws {
        try await waitFor("two connected WebRTC peers") {
            alice.connection.connectionState == .connected && bob.connection.connectionState == .connected
        }
        let first = alice.audio.audibleFrames, second = bob.audio.audibleFrames
        // A frame decoded before the restart cannot satisfy the second check.
        let aliceShade: UInt8 = restart ? 110 : 55
        let bobShade: UInt8 = restart ? 155 : 195
        try await waitFor("decoded sound and the partner's picture on each peer") {
            alice.video.send(aliceShade)
            bob.video.send(bobShade)
            return alice.audio.audibleFrames > first + 2 && bob.audio.audibleFrames > second + 2
                && alice.renderer.saw(bobShade) && bob.renderer.saw(aliceShade)
        }
        try await alice.checkMedia()
        try await bob.checkMedia()
    }
}

@MainActor
private func waitFor(_ step: String, _ ready: () -> Bool) async throws {
    let deadline = ContinuousClock.now + .seconds(8)
    while !ready() {
        try #require(ContinuousClock.now < deadline, "Timed out waiting for \(step)")
        try await Task.sleep(for: .milliseconds(40))
    }
}

@MainActor
private final class Peer {
    private(set) var connection: LKRTCPeerConnection
    let audio: CallLoopbackAudio
    let video: CallLoopbackVideo
    let relay: CallRelay
    let renderer = CallLoopbackRenderer()
    private(set) var sent = 0
    private let factory: LKRTCPeerConnectionFactory
    private let offers: Bool
    private let track: LKRTCAudioTrack
    private let constraints = LKRTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)
    private var watched: LKRTCVideoTrack?
    private(set) var arrivals = [CallSignal]()
    var remoteFingerprint: Substring? {
        connection.remoteDescription.flatMap { CallSDP.fingerprint(in: $0.sdp) }
    }

    init(call: UUID, ticket: WidgetLiveTicket, role: CallSealedSignal.Role, keys: PaeoniaEncryption) throws {
        offers = role == .offerer
        audio = CallLoopbackAudio(frequency: offers ? 500 : 700)
        factory = LKRTCPeerConnectionFactory(
            encoderFactory: LKRTCDefaultVideoEncoderFactory(),
            decoderFactory: LKRTCDefaultVideoDecoderFactory(),
            audioDevice: audio
        )
        let options = LKRTCPeerConnectionFactoryOptions()
        options.disableNetworkMonitor = true
        options.ignoreEthernetNetworkAdapter = true
        options.ignoreWiFiNetworkAdapter = true
        options.ignoreCellularNetworkAdapter = true
        options.ignoreVPNNetworkAdapter = true
        options.ignoreLoopbackNetworkAdapter = false
        factory.setOptions(options)
        connection = try Self.makeConnection(factory, constraints)
        track = factory.audioTrack(with: factory.audioSource(with: constraints), trackId: "audio")
        video = CallLoopbackVideo(factory: factory)
        relay = CallRelay(
            callID: call, devicesVersion: 2, role: role,
            ticketProvider: { _ in ticket }, encryption: keys
        )
        relay.onSignal = { [weak self] message, version in
            self?.arrivals.append(CallSignal(callID: call, devicesVersion: version, message: message))
        }
    }

    private static func makeConnection(
        _ factory: LKRTCPeerConnectionFactory, _ constraints: LKRTCMediaConstraints
    ) throws -> LKRTCPeerConnection {
        let servers = CallIceServers(iceServers: [], relayOnly: false)
        let configuration = CallMediaSession.peerConfiguration(servers: servers)
        return try #require(factory.peerConnection(with: configuration, constraints: constraints, delegate: nil))
    }

    func replaceConnection() throws {
        watched?.remove(renderer)
        watched = nil
        connection.close()
        connection = try Self.makeConnection(factory, constraints)
    }

    func send(_ message: CallSignal.Message) {
        relay.send(message)
        sent += 1
    }

    func close() {
        relay.stop()
        watched?.remove(renderer)
        connection.close()
        audio.terminateDevice()
    }

    func attachTracks() throws {
        let sections: CallVideoSections
        if offers {
            let setup = LKRTCRtpTransceiverInit()
            setup.direction = .sendRecv
            setup.streamIds = ["test"]
            _ = try #require(connection.addTransceiver(with: track, init: setup))
            sections = try #require(CallVideoSections.add(to: connection, init: setup))
        } else {
            sections = try #require(CallVideoSections(connection.transceivers))
        }
        // Use VP8 on both destinations and keep the app's section order and audio policy.
        let codecs = factory.rtpReceiverCapabilities(forKind: kLKRTCMediaStreamTrackKindVideo).codecs
        let vp8 = codecs.filter { $0.name.caseInsensitiveCompare("VP8") == .orderedSame }
        try #require(!vp8.isEmpty)
        for transceiver in connection.transceivers {
            if !offers { transceiver.setDirection(.sendRecv, error: nil) }
            CallCodecs.configure(transceiver, factory: factory)
            if transceiver.mediaType == .audio {
                if !offers { transceiver.sender.track = track }
            } else {
                try transceiver.setCodecPreferences(vp8, error: ())
            }
        }
        let camera = try #require(sections.transceivers[.camera(.first)])
        camera.sender.track = video.track
    }

    func watchVideo() throws {
        let sections = try #require(CallVideoSections(connection.transceivers))
        let incoming = sections.transceivers[.camera(.first)]?.receiver.track as? LKRTCVideoTrack
        let remote = try #require(incoming)
        watched = remote
        remote.add(renderer)
    }

    func checkMedia() async throws {
        let stats = await CallStatsSample.read(connection)
        #expect(stats.mediaPath == .direct)
        #expect(stats.audioReceived.bytesReceived > 0)
        #expect(stats.videoReceived.bytesReceived > 0)
        let local = try #require(connection.localDescription.flatMap { CallSDP.fingerprint(in: $0.sdp) })
        let remote = try #require(remoteFingerprint)
        #expect(local != remote)
        let protected = await hasProtectedLoopback(partner: String(remote))
        #expect(protected)
    }

    /// Check the certificate WebRTC actually received against the fingerprint in the signed description.
    private func hasProtectedLoopback(partner: String) async -> Bool {
        await withCheckedContinuation { continuation in
            connection.statistics { report in
                let stats = report.statistics
                let matches = stats.values.contains { transport in
                    guard transport.type == "transport",
                          transport.values["dtlsState"] as? String == "connected",
                          let cipher = transport.values["srtpCipher"] as? String, !cipher.isEmpty,
                          let certificateID = transport.values["remoteCertificateId"] as? String,
                          let certificate = stats[certificateID],
                          let algorithm = certificate.values["fingerprintAlgorithm"] as? String,
                          let digest = certificate.values["fingerprint"] as? String,
                          partner.caseInsensitiveCompare(algorithm + " " + digest) == .orderedSame,
                          let pairID = transport.values["selectedCandidatePairId"] as? String,
                          let pair = stats[pairID] else { return false }
                    return ["localCandidateId", "remoteCandidateId"].allSatisfy { key in
                        guard let identifier = pair.values[key] as? String, let candidate = stats[identifier] else {
                            return false
                        }
                        return candidate.values["address"] as? String == "127.0.0.1"
                    }
                }
                continuation.resume(returning: matches)
            }
        }
    }

    func negotiate(with others: Peer..., number: Int) async throws {
        let previous = connection.localDescription?.sdp
        let description: LKRTCSessionDescription
        if offers {
            description = try await CallCodecs.withOpusDTX(connection.offer(for: constraints))
        } else {
            description = try await CallCodecs.withOpusDTX(connection.answer(for: constraints))
        }
        try await connection.setLocalDescription(description)
        let candidates = try await gatheredCandidates()
        let sdp = description.sdp
        try #require(!sdp.contains("a=candidate:"))
        if let previous {
            let fragment = try #require(CallSDP.ufrag(in: sdp))
            try #require(fragment != CallSDP.ufrag(in: previous))
            try #require(CallSDP.fingerprint(in: sdp) == CallSDP.fingerprint(in: previous))
        }
        let setup: CallSignal.Message = offers ? .offer(sdp: sdp, number: number) : .answer(sdp: sdp, number: number)
        for other in others { other.arrivals.removeAll() }
        let messages = [setup] + candidates.map(CallSignal.Message.candidate)
        let expected = messages.map {
            CallSignal(callID: relay.callID, devicesVersion: relay.devicesVersion, message: $0)
        }
        for message in messages { send(message) }
        for other in others {
            try await waitFor("ordered signed description and candidates") { other.arrivals.count >= messages.count }
            try #require(other.arrivals == expected)
            try await other.accept(description: sdp, type: offers ? .offer : .answer)
        }
    }

    private func accept(description sdp: String, type: LKRTCSdpType) async throws {
        let received: String
        switch arrivals[0].message {
        case let .offer(value, _), let .answer(value, _):
            received = value
        default:
            throw Failure.unexpectedSignal
        }
        let fingerprint = try #require(CallSDP.fingerprint(in: sdp))
        try #require(CallSDP.fingerprint(in: received) == fingerprint)
        try await connection.setRemoteDescription(LKRTCSessionDescription(type: type, sdp: received))
        for arrival in arrivals.dropFirst() {
            guard case let .candidate(remote) = arrival.message else { throw Failure.unexpectedSignal }
            try await connection.add(LKRTCIceCandidate(
                sdp: remote.sdp, sdpMLineIndex: remote.sdpMLineIndex, sdpMid: remote.sdpMid
            ))
        }
    }

    /// The app gathers continually. One local network can supply multiple
    /// candidates, and the selected one need not be the first to arrive.
    private func gatheredCandidates() async throws -> [CallIceCandidate] {
        var previous = [CallIceCandidate]()
        try await waitFor("loopback UDP candidates") {
            let current = self.localCandidates
            defer { previous = current }
            return !current.isEmpty && current == previous
        }
        return previous
    }

    private var localCandidates: [CallIceCandidate] {
        guard let sdp = connection.localDescription?.sdp else { return [] }
        var candidates = [CallIceCandidate]()
        for line in sdp.split(whereSeparator: \.isNewline) where line.hasPrefix("a=candidate:") {
            let fields = line.split(separator: " ")
            guard fields.count >= 8, fields[2].lowercased() == "udp",
                  fields[4] == "127.0.0.1", fields[7] == "host" else { continue }
            candidates.append(CallIceCandidate(
                sdp: String(line.dropFirst(2)), sdpMid: connection.transceivers.first?.mid, sdpMLineIndex: 0
            ))
        }
        return candidates
    }

    private enum Failure: Error { case unexpectedSignal }
}
