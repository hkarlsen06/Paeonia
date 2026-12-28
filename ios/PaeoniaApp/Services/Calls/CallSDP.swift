import Foundation

/// Reads the parts of session descriptions and candidates that the call needs.
nonisolated enum CallSDP {
    /// The connection's DTLS certificate fingerprint (`a=fingerprint:`). A new connection has a
    /// new certificate, so its fingerprint tells it from the one before.
    static func fingerprint(in sdp: String) -> Substring? {
        attribute("a=fingerprint:", in: sdp)
    }

    /// The ICE username fragment (`a=ice-ufrag:`), which a new connection or an ICE restart changes.
    static func ufrag(in sdp: String) -> Substring? {
        attribute("a=ice-ufrag:", in: sdp)
    }

    /// The username fragment a candidate line names (`... ufrag <ufrag> ...`), or nil when it names none.
    static func candidateUfrag(_ candidate: String) -> Substring? {
        let words = candidate.split(separator: " ")
        guard let index = words.firstIndex(of: "ufrag"), words.indices.contains(index + 1) else { return nil }
        return words[index + 1]
    }

    /// Whether an audio codec in the description is RED (`a=rtpmap:63 red/48000/2`).
    static func listsRED(_ sdp: String) -> Bool {
        sdp.split(whereSeparator: \.isNewline).contains { line in
            line.hasPrefix("a=rtpmap:") && line.lowercased().contains(" red/48000")
        }
    }

    /// A candidate line as a phone that hides its address may send it: nil unless it's the relay's. After the
    /// relay's address WebRTC can name the phone's own public one (`raddr`), which is blanked.
    static func hidingAddress(inCandidate line: String) -> String? {
        var words = line.components(separatedBy: " ")
        guard value(after: "typ", in: words) == "relay" else { return nil }
        for (name, blank) in [("raddr", "0.0.0.0"), ("rport", "0")] {
            guard let index = words.firstIndex(of: name), words.indices.contains(index + 1) else { continue }
            words[index + 1] = blank
        }
        return words.joined(separator: " ")
    }

    /// A description as a phone that hides its address may send it. Besides its candidate lines, WebRTC writes
    /// the likeliest one into each section's `c=` and `a=rtcp:` line, which a phone with ICE never reads.
    static func hidingAddresses(in sdp: String) -> String {
        let lines = sdp.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            if line.hasPrefix("a=candidate:") { return hidingAddress(inCandidate: String(line)) }
            if line.hasPrefix("c=") { return "c=IN IP4 0.0.0.0" }
            if line.hasPrefix("a=rtcp:") { return "a=rtcp:9 IN IP4 0.0.0.0" }
            return String(line)
        }
        return lines.map { $0 + "\r\n" }.joined()
    }

    private static func value(after name: String, in words: [String]) -> String? {
        guard let index = words.firstIndex(of: name), words.indices.contains(index + 1) else { return nil }
        return words[index + 1]
    }

    private static func attribute(_ prefix: String, in sdp: String) -> Substring? {
        sdp.split(whereSeparator: \.isNewline).first { $0.hasPrefix(prefix) }?.dropFirst(prefix.count)
    }
}
