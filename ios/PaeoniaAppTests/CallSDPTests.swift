import Testing
@testable import PaeoniaApp

struct CallSDPTests {
    @Test func readsTheConnectionsFingerprintAcrossItsLines() {
        let sdp = [
            "v=0",
            "o=- 4611731400430051336 2 IN IP4 127.0.0.1",
            "a=group:BUNDLE 0 1 2",
            "m=audio 9 UDP/TLS/RTP/SAVPF 111",
            "a=ice-ufrag:Xq7e",
            "a=fingerprint:sha-256 4A:AD:B9:B1:3F:82:18:3B",
            "a=setup:actpass",
            "m=video 9 UDP/TLS/RTP/SAVPF 96",
            "a=fingerprint:sha-256 4A:AD:B9:B1:3F:82:18:3B",
        ].joined(separator: "\r\n") + "\r\n"
        #expect(CallSDP.fingerprint(in: sdp) == "sha-256 4A:AD:B9:B1:3F:82:18:3B")
        #expect(CallSDP.ufrag(in: sdp) == "Xq7e")
        #expect(CallSDP.fingerprint(in: "v=0\r\na=setup:actpass\r\n") == nil)
    }

    @Test func readsTheUfragACandidateNames() {
        let candidate = "candidate:842163049 1 udp 1677729535 192.0.2.7 51234 typ srflx raddr 10.0.0.2 rport 51234 "
            + "generation 0 ufrag Xq7e network-id 1 network-cost 10"
        #expect(CallSDP.candidateUfrag(candidate) == "Xq7e")
        #expect(CallSDP.candidateUfrag("candidate:1 1 udp 2122260223 10.0.0.2 51234 typ host") == nil)
    }

    /// The lines are WebRTC's own, from a phone behind a router with a relay.
    @Test func aPhoneThatHidesItsAddressSendsOnlyTheRelays() {
        let tail = "generation 0 ufrag Xq7e network-id 1 network-cost 10"
        let own = [
            "candidate:1 1 udp 2122260223 10.0.0.2 51234 typ host \(tail)",
            "candidate:2 1 udp 1677729535 192.0.2.7 51234 typ srflx raddr 10.0.0.2 rport 51234 \(tail)",
            "candidate:3 1 udp 1677729535 192.0.2.7 51234 typ prflx raddr 10.0.0.2 rport 51234 \(tail)",
            "candidate:4 1 tcp 1518280447 2001:db8::7 9 typ host tcptype active \(tail)",
            "candidate:6 1 udp 2122262783 2001:db8::7 51236 typ host \(tail)",
            "candidate:7 1 udp 1677732095 2001:db8::7 51236 typ srflx raddr 2001:db8::7 rport 51236 \(tail)",
        ]
        let relay = "candidate:5 1 udp 25108223 203.0.113.9 60000 typ relay raddr 192.0.2.7 rport 51234 \(tail)"
        let hidden = "candidate:5 1 udp 25108223 203.0.113.9 60000 typ relay raddr 0.0.0.0 rport 0 \(tail)"
        #expect(own.allSatisfy { CallSDP.hidingAddress(inCandidate: $0) == nil })
        #expect(CallSDP.hidingAddress(inCandidate: relay) == hidden)

        let sdp = ([
            "v=0", "o=- 4611731400430051336 2 IN IP4 127.0.0.1", "s=-", "t=0 0",
            "m=audio 51234 UDP/TLS/RTP/SAVPF 111", "c=IN IP4 192.0.2.7", "a=rtcp:51235 IN IP4 192.0.2.7",
        ] + own.map { "a=" + $0 } + ["a=" + relay, "a=ice-ufrag:Xq7e", "a=mid:0"]).joined(separator: "\r\n") + "\r\n"
        let sent = CallSDP.hidingAddresses(in: sdp)
        #expect(!sent.contains("192.0.2.7") && !sent.contains("10.0.0.2") && !sent.contains("2001:db8::7"))
        #expect(sent.contains("a=" + hidden + "\r\n"))
        #expect(CallSDP.ufrag(in: sent) == "Xq7e" && sent.hasSuffix("a=mid:0\r\n"))

        let host = CallIceCandidate(sdp: own[0], sdpMid: "0", sdpMLineIndex: 0)
        #expect(CallSignal.Message.candidate(host).hidingAddress == nil)
        #expect(CallSignal.Message.heart.hidingAddress == .heart)
    }
}
