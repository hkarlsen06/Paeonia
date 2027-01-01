import Foundation

/// How much louder a quiet voice message plays. Loudness is in LUFS, and the limits come from measuring made-up speech
/// and noise, encoded as the app records (2027-01-01).
nonisolated enum VoiceBoost {
    /// What podcasts aim for in mono.
    private static let target: Float = -19
    /// Four times the amplitude. More mostly lifts the room and what the compression left behind.
    private static let most: Float = 12
    /// A smaller step is hard to hear, so a message this close to the target plays as it was sent.
    private static let least: Float = 3
    /// Anything fainter is a recording with nobody near the phone.
    private static let faintest: Float = -50
    /// How far a voice stands out from the quietest moments. Fast speech without pauses reaches 14 dB. Wind
    /// reaches 13, and steady noise 1.
    private static let clearVoice: Float = 14
    /// As loud as the room may get, which keeps it more than 20 dB under a voice at the target.
    private static let loudestNoise: Float = -42
    /// -2 dBFS. The sound between two samples can rise about 1 dB higher when the phone plays it.
    static let ceiling: Float = 0.794

    /// The boost in decibels. Zero plays the message as it was sent.
    static func decibels(speech: Float, noise: Float) -> Float {
        guard speech >= faintest, speech - noise >= clearVoice else { return 0 }
        let boost = min(target - speech, most, loudestNoise - noise)
        return boost >= least ? boost : 0
    }

    /// The gain at the start of every 10 ms frame, from each frame's highest sample. A tap on the phone or a laugh
    /// that would pass the ceiling gets less, and so does the sound right around it, so the volume dips softly.
    ///
    /// The lowest gain within three frames, averaged over two frames to each side, never passes what a frame or the
    /// one before it allows. That holds the ceiling while the volume glides from one frame to the next.
    static func gains(peaks: [Float], decibels: Float) -> [Float] {
        let full = pow(10, decibels / 20)
        let allowed = peaks.map { $0 * full > ceiling ? ceiling / $0 : full }
        let lowest = allowed.indices.map { near($0, 3, in: allowed).min() ?? full }
        return lowest.indices.map { index in
            let gains = near(index, 2, in: lowest)
            return gains.reduce(0, +) / Float(gains.count)
        }
    }

    private static func near(_ index: Int, _ distance: Int, in gains: [Float]) -> ArraySlice<Float> {
        gains[max(0, index - distance)...min(gains.count - 1, index + distance)]
    }
}
