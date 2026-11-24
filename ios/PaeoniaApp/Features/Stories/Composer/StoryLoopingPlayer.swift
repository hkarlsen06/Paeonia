import AVFoundation

/// Plays one video on a loop with its sound, for the composer's preview, so the person
/// hears what they recorded before they share it. The app's resting audio session
/// (`PaeoniaAudioSession`) is ambient, so the silent switch mutes it and music keeps
/// playing. It lives in the model, outside the view body, so a redraw never makes a new
/// player.
final class StoryLoopingPlayer {
    let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?

    init() {
        player.preventsDisplaySleepDuringVideoPlayback = false
    }

    /// Matches the editor's sound button, so the preview sounds like the shared video.
    var isMuted: Bool {
        get { player.isMuted }
        set { player.isMuted = newValue }
    }

    /// A new video starts with its sound on.
    func play(_ fileURL: URL) {
        stop()
        player.isMuted = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: fileURL))
        player.play()
    }

    func stop() {
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
    }
}
