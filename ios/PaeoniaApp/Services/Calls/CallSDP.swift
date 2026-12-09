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

    private static func attribute(_ prefix: String, in sdp: String) -> Substring? {
        sdp.split(whereSeparator: \.isNewline).first { $0.hasPrefix(prefix) }?.dropFirst(prefix.count)
    }
}
