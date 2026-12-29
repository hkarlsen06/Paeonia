import AVFoundation
import Testing
@testable import PaeoniaApp

/// The play button in the full-screen viewer says what the video does.
@MainActor
struct PaeoniaVideoTransportTests {
    /// VoiceOver takes hold of the slider and lets go at once, before the video has reported its pause.
    @Test func aStepOnTheSliderKeepsTheVideoPlaying() async throws {
        let (transport, player) = try await playing()
        defer { transport.stop() }
        transport.beginScrubbing()
        transport.scrub(to: 3)
        transport.endScrubbing()
        try await Task.sleep(for: .seconds(1))
        #expect(transport.isPlaying)
        #expect(player.timeControlStatus != .paused)
    }

    /// The system pauses the video for an alarm or headphones that come out.
    @Test func aPauseFromTheSystemShowsPlay() async throws {
        let (transport, player) = try await playing()
        defer { transport.stop() }
        player.pause()
        try await wait { !transport.isPlaying }
        transport.togglePlayback()
        try await wait { player.timeControlStatus != .paused }
        #expect(transport.isPlaying)
    }

    /// Ten seconds of silence.
    private func playing() async throws -> (PaeoniaVideoTransport, AVPlayer) {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).caf")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 8_000, channels: 1))
        let silence = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 80_000))
        silence.frameLength = 80_000
        try AVAudioFile(forWriting: url, settings: format.settings).write(from: silence)
        let transport = PaeoniaVideoTransport()
        let player = AVPlayer(url: url)
        transport.bind(player)
        try await wait { player.timeControlStatus == .playing }
        return (transport, player)
    }

    private func wait(until isDone: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while !isDone(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        try #require(isDone())
    }
}
