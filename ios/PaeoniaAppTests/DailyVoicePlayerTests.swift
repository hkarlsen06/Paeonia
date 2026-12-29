import AVFoundation
import Foundation
import Testing
@testable import PaeoniaApp

@MainActor
@Suite(.serialized)
struct DailyVoicePlayerTests {
    /// Ten silent seconds, as a voice message is stored.
    private func clip() throws -> Data {
        let url = URL.temporaryDirectory.appending(path: "clip-\(UUID().uuidString).m4a")
        defer { try? FileManager.default.removeItem(at: url) }
        do {
            let file = try AVAudioFile(forWriting: url, settings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 1,
            ])
            let frames = AVAudioFrameCount(441_000)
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
