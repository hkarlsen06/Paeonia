import Foundation
@preconcurrency import LiveKitWebRTC

/// One reading of the partner's voice.
nonisolated struct CallVoiceSample: Equatable, Sendable {
    /// WebRTC's level of the last audio packet played, linear from 0 to 1. It comes from the audio
    /// level the sender's phone puts in every packet (RFC 6464), which WebRTC negotiates by default.
    let level: Double
    /// Tells a new packet from the same one read twice.
    let rtpTimestamp: UInt32

    /// Nil while no packet has played.
    static func read(_ connection: LKRTCPeerConnection) -> CallVoiceSample? {
        guard let receiver = connection.transceivers.first(where: { $0.mediaType == .audio })?.receiver else {
            return nil
        }
        for source in receiver.sources where source.sourceType == .SSRC {
            if let level = source.audioLevel {
                return CallVoiceSample(level: level.doubleValue, rtpTimestamp: source.rtpTimestamp)
            }
        }
        return nil
    }
}

/// Turns voice samples into the 0 to 1 level the call screen's ring shows.
nonisolated struct CallVoiceMeter {
    /// How often the screen reads a sample.
    static let interval = Duration.milliseconds(50)

    /// Quiet room to loud speech, in dB below full scale. Speech from the probe's fake
    /// microphone sits near the top, a quiet room near the bottom.
    private static let quiet = -50.0
    private static let loud = -15.0
    /// A full ring drains in half a second, so syllables read as one phrase.
    private static let release = 0.1
    /// Reads in a row with no new packet before the partner counts as silent. DTX stops the
    /// packets in silence, and WebRTC keeps reporting the last level.
    private static let staleReads = 3

    private(set) var level = 0.0
    private var lastTimestamp: UInt32?
    private var staleCount = 0

    /// Takes the next read and returns the level to show.
    mutating func add(_ sample: CallVoiceSample?) -> Double {
        var target = 0.0
        if let sample {
            staleCount = sample.rtpTimestamp == lastTimestamp ? staleCount + 1 : 0
            lastTimestamp = sample.rtpTimestamp
            if staleCount < Self.staleReads, sample.level > 0 {
                let decibels = 20 * log10(sample.level)
                target = min(max((decibels - Self.quiet) / (Self.loud - Self.quiet), 0), 1)
            }
        } else {
            lastTimestamp = nil
            staleCount = 0
        }
        level = max(target, level - Self.release)
        return level
    }
}
