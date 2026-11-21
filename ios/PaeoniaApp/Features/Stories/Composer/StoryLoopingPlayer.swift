import AVFoundation

/// Plays one video muted and on a loop, for the composer's preview. It lives in the
/// model, outside the view body, so a redraw never makes a new player.
final class StoryLoopingPlayer {
    let player = AVQueuePlayer()
    private var looper: AVPlayerLooper?

    init() {
        player.isMuted = true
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
