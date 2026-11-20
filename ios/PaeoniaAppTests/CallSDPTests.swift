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
}
