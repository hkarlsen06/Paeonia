import AVFoundation
import UIKit

/// A Live Photo's clip in the full-screen viewer. As in the Photos app, it plays over the photo,
/// zoomed with it, for as long as the person holds the photo, and fades back to the photo when
/// they let go. VoiceOver plays it once through. Its sound follows the silent switch, and is off
/// during a call.
final class PaeoniaLivePhotoPlayback {
    /// Lies over the photo inside its zoom view, clear until the clip plays.
    let view = StoryPlayerLayerView.PlayerView()

    private let loadClip: @Sendable () async throws -> URL
    private var player: AVPlayer?
    private var loading: Task<Void, Never>?
    private var endObserver: (any NSObjectProtocol)?
    private var isHeld = false
    private var wantsToPlay = false

    init(loadClip: @escaping @Sendable () async throws -> URL) {
        self.loadClip = loadClip
        view.playerLayer.videoGravity = .resizeAspectFill
        view.alpha = 0
        view.isUserInteractionEnabled = false
        view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.accessibilityIgnoresInvertColors = true
    }

    isolated deinit {
        loading?.cancel()
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
    }

    /// Plays over and over while held.
    func hold(_ isHeld: Bool) {
        self.isHeld = isHeld
        if isHeld { play() } else { stop() }
    }

    /// Plays once through from the start.
    func play() {
        wantsToPlay = true
        guard let player else { return prepare() }
        player.isMuted = PaeoniaAudioSession.isCallActive
        if !player.isMuted { PaeoniaAudioSession.useAmbient() }
        player.seek(to: .zero)
        player.play()
        UIView.animate(withDuration: PaeoniaMotion.motionFast) { self.view.alpha = 1 }
    }

    func stop() {
        isHeld = false
        wantsToPlay = false
        // The clip keeps moving while it fades, so the photo does not snap back.
        UIView.animate(withDuration: PaeoniaMotion.motionDefault) {
            self.view.alpha = 0
        } completion: { _ in
            if !self.wantsToPlay { self.player?.pause() }
        }
    }

    /// Loads the clip ahead, so a hold plays at once. A clip that fails to load tries again on
    /// the next hold.
    func prepare() {
        guard player == nil, loading == nil else { return }
        loading = Task { [weak self, loadClip] in
            let url = try? await loadClip()
            guard let self, !Task.isCancelled else { return }
            loading = nil
            guard let url else { return }
            let item = AVPlayerItem(url: url)
            let player = AVPlayer(playerItem: item)
            player.allowsExternalPlayback = false
            player.preventsDisplaySleepDuringVideoPlayback = false
            endObserver = NotificationCenter.default.addObserver(
                forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated { self?.didPlayToEnd() }
            }
            self.player = player
            view.playerLayer.player = player
            if wantsToPlay { play() }
        }
    }

    private func didPlayToEnd() {
        if isHeld { play() } else { stop() }
    }
}
