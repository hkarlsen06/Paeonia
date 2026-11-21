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

    func play(_ fileURL: URL) {
        stop()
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
