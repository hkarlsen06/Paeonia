import AVFoundation
import Testing
@testable import PaeoniaApp

struct CallSoundHistoryTests {
    private let history = CallSoundHistory()

    @Test func aShortBreakInThisPhonesSoundStaysSilentInPlace() throws {
        try add(0.5, seconds: 0.1, from: .ownVoice, endingAt: 10.1)
        try add(0.5, seconds: 0.1, from: .ownVoice, endingAt: 10.4)

        let piece = try #require(history.piece(from: 10, to: 10.4))

        #expect(piece.samples(from: 10.02, to: 10.08).allSatisfy { $0 == 0.5 })
        #expect(piece.samples(from: 10.12, to: 10.28).allSatisfy { $0 == 0 })
        #expect(piece.samples(from: 10.32, to: 10.38).allSatisfy { $0 == 0.5 })
    }

    @Test func whatWasSaidWhileMutedStaysSilentWhenItArrivesAfterTheUnmute() throws {
        var mute = CallMicrophoneMute()
        mute.set(true, at: 10.03)
        mute.set(false, at: 10.07)
        try add(0.5, seconds: 0.1, from: .ownVoice, endingAt: 10.1) { mute.isHeard(at: $0) ? 1 : 0 }

        let piece = try #require(history.piece(from: 10, to: 10.1))

        #expect(piece.samples(from: 10.03, to: 10.07).allSatisfy { $0 == 0 })
        #expect(piece.samples(from: 10.08, to: 10.1).allSatisfy { $0 == 0.5 })
    }

    @Test func louderVoicesTogetherStayLouderWithoutPassingFullScale() throws {
        try add(0.8, seconds: 0.1, from: .partner, endingAt: 10.1)
        try add(0.8, seconds: 0.05, from: .ownVoice, endingAt: 10.05)
        try add(0.9, seconds: 0.05, from: .ownVoice, endingAt: 10.1)

        let piece = try #require(history.piece(from: 10, to: 10.1))
        let loud = try #require(piece.samples(from: 10.02, to: 10.03).first)
        let louder = try #require(piece.samples(from: 10.07, to: 10.08).first)

        #expect(loud < louder)
        #expect(louder < 1)
    }

    private func add(
        _ value: Float,
        seconds: TimeInterval,
        from side: CallSoundHistory.Side,
        endingAt end: TimeInterval,
        level: ((TimeInterval) -> Float)? = nil
    ) throws {
        let format = try #require(CallSoundHistory.format)
        let frames = AVAudioFrameCount(seconds * CallSoundHistory.sampleRate)
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let channel = try #require(buffer.floatChannelData?[0])
        channel.update(repeating: value, count: Int(frames))
        history.add(buffer, from: side, at: end, level: level)
    }
}
