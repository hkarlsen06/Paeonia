import AVFoundation
import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
@Suite(.serialized)
struct DailyVoicePlayerTests {
    /// Silence, as a voice message is stored.
    private func clip(seconds: Int = 10) throws -> Data {
        let url = URL.temporaryDirectory.appending(path: "clip-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            ])
            let frames = AVAudioFrameCount(seconds * 44_100)
            let buffer = try #require(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: frames))
            buffer.frameLength = frames
            try file.write(from: buffer)
        }
        return try Data(contentsOf: url)
    }

    private func routeChanged(_ reason: AVAudioSession.RouteChangeReason) {
        NotificationCenter.default.post(
            name: AVAudioSession.routeChangeNotification, object: AVAudioSession.sharedInstance(),
            userInfo: [AVAudioSessionRouteChangeReasonKey: reason.rawValue]
        )
    }

    /// A long clip takes longer to get ready.
    @Test func theLastTappedClipPlays() async throws {
        let (long, short) = (DailyVoicePlayer(), DailyVoicePlayer())
        try long.stage(data: clip(seconds: 60), fallbackDuration: 60)
        try short.stage(data: clip(seconds: 2), fallbackDuration: 2)
        long.togglePlay()
        short.togglePlay()
        #expect(await waitUntil { short.isPlaying })
        try await Task.sleep(for: .milliseconds(500))
        #expect(short.isPlaying)
        #expect(!long.isPlaying)
        short.stop()
    }

    @Test func aClipStartsWhereTheSliderIs() async throws {
        let player = DailyVoicePlayer()
        try player.stage(data: clip(), fallbackDuration: 10)
        player.seek(to: 0.5)
        player.togglePlay()
        #expect(await waitUntil { player.isPlaying })
        #expect(player.progress >= 0.5)
        player.stop()
    }

    /// The rest would otherwise play out loud from the phone.
    @Test func aClipPausesWhereItIsWhenTheHeadphonesComeOut() async throws {
        let player = DailyVoicePlayer()
        #expect(try player.load(data: clip()))
        player.togglePlay()
        #expect(await waitUntil { player.progress > 0 })

        routeChanged(.newDeviceAvailable)
        try await Task.sleep(for: .milliseconds(300))
        #expect(player.isPlaying)

        routeChanged(.oldDeviceUnavailable)
        #expect(await waitUntil { !player.isPlaying })
        #expect(player.progress > 0)
        player.stop()
    }
}
