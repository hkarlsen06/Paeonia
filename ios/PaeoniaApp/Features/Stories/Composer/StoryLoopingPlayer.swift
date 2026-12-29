import AVFoundation
import Observation

/// Plays one video on a loop with its sound, for the composer's preview, so the person
/// hears what they recorded before they share it. The app's resting audio session
/// (`PaeoniaAudioSession`) is ambient, so the silent switch mutes it and music keeps
/// playing. During a call it stays silent. It lives in the model, outside the view body, so a
/// redraw never makes a new player.
@Observable
final class StoryLoopingPlayer {
    let player = AVQueuePlayer()
    /// Nil while the video is not meant to play.
    private(set) var standstill: VideoStandstill?
    private var looper: AVPlayerLooper?
    private var interruptionEnd: InterruptionEnd?
    private var loopObserver: NSKeyValueObservation?
    private let isInCall: () -> Bool

    init(isInCall: @escaping () -> Bool = { PaeoniaAudioSession.isCallActive }) {
        self.isInCall = isInCall
        player.preventsDisplaySleepDuringVideoPlayback = false
        interruptionEnd = InterruptionEnd { [weak self] in self?.applyPlaying() }
        // Each time around, for a call that began or ended meanwhile.
        loopObserver = player.observe(\.currentItem) { [weak self] _, _ in
            Task { @MainActor in self?.applySound() }
        }
    }

    /// Matches the editor's sound button, so the preview sounds like the shared video.
    var isMuted = false {
        didSet { applySound() }
    }

    /// Off while the person is on another screen or out of the app. The video waits without a sound, and
    /// goes on when they are back.
    var isOnScreen = true {
        didSet { applyPlaying() }
    }

    /// Goes on from the same place after iOS has paused it.
    func playOn() { applyPlaying() }

    private func applyPlaying() {
        guard looper != nil else { return }
        applySound()
        if !isOnScreen { standstill = nil } else if standstill == nil { standstill = VideoStandstill(of: player) }
        if isOnScreen { player.play() } else { player.pause() }
    }

    private func applySound() {
        player.isMuted = isMuted || isInCall()
    }

    /// A new video starts with its sound on.
    func play(_ fileURL: URL) {
        stop()
        isMuted = false
        looper = AVPlayerLooper(player: player, templateItem: AVPlayerItem(url: fileURL))
        applyPlaying()
    }

    func stop() {
        standstill = nil
        player.pause()
        looper?.disableLooping()
        looper = nil
        player.removeAllItems()
    }
}
