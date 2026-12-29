import AVFoundation
import Testing
import UIKit
@testable import PaeoniaApp

/// What the camera holds while the person is elsewhere, and while something is on its way.
@MainActor
struct StoryComposerModelTests {
    /// A video can be ready after the person went to another tab, and its sound would play there.
    @Test func aVideoIsSilentUntilThePersonIsBack() async throws {
        let composer = StoryComposerModel()
        defer { composer.close() }
        composer.updateCamera(isAppActive: false)
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        try Data(repeating: 7, count: 64).write(to: url)
        let video = PreparedVideo(fileURL: url, width: 9, height: 16, durationMs: 1_000, byteSize: 64)
        #expect(await composer.restore(.video(video)) { true })
        #expect(composer.previewPlayer.player.rate == 0)

        composer.updateCamera(isAppActive: true)
        #expect(composer.previewPlayer.player.rate == 1)
        composer.updateCamera(isAppActive: false)
        #expect(composer.previewPlayer.player.rate == 0)
    }

    /// The system pauses the video for an alarm and never starts it again.
    @Test func aVideoGoesOnAfterAnAlarm() throws {
        let playback = StoryLoopingPlayer()
        defer { playback.stop() }
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).mp4")
        try Data(repeating: 7, count: 64).write(to: url)
        playback.play(url)
        playback.player.pause()
        endAlarm()
        #expect(playback.player.rate == 1)

        playback.isOnScreen = false
        endAlarm()
        #expect(playback.player.rate == 0)
    }

    /// The preview would talk over a call, and its own mute has to last through one.
    @Test func aVideoIsSilentDuringACall() throws {
        var isInCall = true
        let playback = StoryLoopingPlayer { isInCall }
        defer { playback.stop() }
        playback.play(FileManager.default.temporaryDirectory.appending(path: "none.mp4"))
        #expect(playback.player.isMuted)

        isInCall = false
        playback.isOnScreen = true
        #expect(!playback.player.isMuted)
        playback.isMuted = true
        playback.isOnScreen = true
        #expect(playback.player.isMuted)
    }

    private func endAlarm() {
        NotificationCenter.default.post(name: AVAudioSession.resumptionRecommendationNotification, object: nil)
    }

    /// The shutter opens only once the chosen photo shows, or the press would throw it away.
    @Test func theShutterWaitsForAChosenPhoto() async throws {
        let composer = StoryComposerModel()
        defer { composer.close() }
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 3_000, height: 4_000)).jpegData(
            withCompressionQuality: 0.9
        ) { $0.fill(CGRect(x: 0, y: 0, width: 3_000, height: 4_000)) }
        var hasBegun = false
        let choosing = Task {
            await composer.showPhoto {
                hasBegun = true
                return picture
            }
        }
        while !hasBegun { await Task.yield() }
        while composer.media == nil {
            composer.takePhoto()
            #expect(composer.shutter == .idle)
            await Task.yield()
        }
        await choosing.value
        guard case let .photo(data, _) = composer.media else {
            Issue.record("The chosen photo is gone")
            return
        }
        #expect(data == picture)
        #expect(!composer.isPreparing)
    }
}
