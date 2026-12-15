import CryptoKit
import Foundation

/// Synthetic SDP and ICE. No call media, microphone, TURN, STUN or external peers.
private struct Audio {
    let ufrag = String(UUID().encryptionID.prefix(8))
    let password = UUID().encryptionID.replacingOccurrences(of: "-", with: "")
    let fingerprint = SHA256.hash(data: P256.Signing.PrivateKey().publicKey.derRepresentation)
        .map { String(format: "%02X", $0) }.joined(separator: ":")
    let address: String

    func description(setup: String) -> String {
        [
            "v=0", "o=- 524498 2 IN IP4 127.0.0.1", "s=-", "t=0 0", "a=group:BUNDLE 0",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111", "c=IN IP4 0.0.0.0", "a=mid:0", "a=rtcp-mux",
            "a=ice-ufrag:\(ufrag)", "a=ice-pwd:\(password)", "a=fingerprint:sha-256 \(fingerprint)",
            "a=setup:\(setup)", "a=rtpmap:111 opus/48000/2", "a=sendrecv", "",
        ].joined(separator: "\r\n")
    }

    var ice: CallSignal.Message {
        .candidate(CallIceCandidate(
            sdp: "candidate:1 1 udp 2122260223 \(address) 53705 typ host generation 0 ufrag \(ufrag)",
            sdpMid: "0", sdpMLineIndex: 0
        ))
    }

    func wire(_ signal: CallSignal, from device: Device, using sender: inout CallSignalSeal) throws -> String {
        let bytes = try sender.seal(signal)
        let text = String(decoding: bytes, as: UTF8.self)
        let envelope = try JSONDecoder().decode(CallSealedEnvelope.self, from: bytes).call
        try require(envelope.callID == signal.callID && envelope.sealed.hasPrefix("p1.s."), "sealed call envelope")
        let identity = try device.client.encryption.requireIdentity()
        let header = try device.client.encryption.inspect(envelope.sealed)
        try require(header.device == identity.deviceID && header.epoch == identity.epochID, "call sender installation and epoch")
        for value in [address, password, ufrag, fingerprint, "a=ice-", "a=fingerprint:", "candidate:", "devices_version"] {
            try require(!text.contains(value), "opaque call setup")
        }
        return text
    }
}

extension Room {
    /// Return the actual relayed ciphertext so a stale session can check its eligibility independently.
    func negotiate(_ call: UUID, between alice: Device, and bob: Device) async throws -> Data {
        let a = Audio(address: "192.0.2.7")
        let b = Audio(address: "198.51.100.9")
        var caller = CallSignalSeal(callID: call, role: .offerer, encryption: alice.client.encryption)
        var callee = CallSignalSeal(callID: call, role: .answerer, encryption: bob.client.encryption)
        let offer = CallSignal.Message.offer(sdp: a.description(setup: "actpass"), number: 7)
        let outgoing = [offer, a.ice].map { CallSignal(callID: call, devicesVersion: 1, message: $0) }
        let first = try await deliver(outgoing.map { try a.wire($0, from: alice, using: &caller) })
        for (wire, expected) in zip(first, outgoing) {
            try require(try callee.open(Data(wire.utf8)) == expected, "verified offer and ICE")
        }
        let answer = CallSignal.Message.answer(sdp: b.description(setup: "active"), number: 7)
        let returning = [answer, b.ice].map { CallSignal(callID: call, devicesVersion: 2, message: $0) }
        let reply = try await deliver(returning.map { try b.wire($0, from: bob, using: &callee) }, reverse: true)
        for (wire, expected) in zip(reply, returning) {
            try require(try caller.open(Data(wire.utf8)) == expected, "fingerprint-bound answer and ICE")
        }
        let sealed = Data(first[0].utf8)
        do {
            _ = try callee.open(sealed)
            throw Failure("duplicate offer accepted")
        } catch CallSignalSeal.Refusal.replayed {}
        return sealed
    }
}

extension Device {
    func requireNoAccess(canvas: String, offer: Data, call: UUID) throws {
        do {
            _ = try LiveFrameSeal.open(canvas, room: .canvas, encryption: client.encryption)
            throw Failure("cross-epoch live frame accepted")
        } catch LiveFrameSeal.Refusal.staleEpoch {}
        var receiver = CallSignalSeal(callID: call, role: .answerer, encryption: client.encryption)
        do {
            _ = try receiver.open(offer)
            throw Failure("cross-epoch call accepted")
        } catch ContentProtectionError.revoked {}
    }

    /// A still-running old app can sign using its previous session. The verified partner must
    /// reject those messages even when it still has access to earlier shared history.
    func requireRetired(by partner: Device, call: UUID) throws {
        var live = LiveFrameSeal(room: .canvas, encryption: client.encryption)
        let frame = try live.seal(#"{"type":"hello","needsCanvas":true}"#)
        do {
            _ = try LiveFrameSeal.open(frame, room: .canvas, encryption: partner.client.encryption)
            throw Failure("retired canvas sender")
        } catch LiveFrameSeal.Refusal.staleEpoch {}
        var sender = CallSignalSeal(callID: call, role: .answerer, encryption: client.encryption)
        let candidate = CallSignal(callID: call, devicesVersion: 2, message: Audio(address: "192.0.2.9").ice)
        let wire = try sender.seal(candidate)
        var current = CallSignalSeal(callID: call, role: .offerer, encryption: partner.client.encryption)
        do {
            _ = try current.open(wire)
            throw Failure("retired call sender")
        } catch ContentProtectionError.revoked {}
    }

    func requireLocked(call: UUID) throws {
        var drawing = LiveFrameSeal(room: .canvas, encryption: client.encryption)
        do {
            _ = try drawing.seal(#"{"type":"hello","needsCanvas":true}"#)
            throw Failure("locked drawing sender")
        } catch ContentProtectionError.locked {}
        var callee = CallSignalSeal(callID: call, role: .answerer, encryption: client.encryption)
        let candidate = CallSignal(callID: call, devicesVersion: 2, message: Audio(address: "192.0.2.9").ice)
        do {
            _ = try callee.seal(candidate)
            throw Failure("locked call sender")
        } catch ContentProtectionError.locked {}
    }
}
