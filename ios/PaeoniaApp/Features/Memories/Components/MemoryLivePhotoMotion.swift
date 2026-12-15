import AVFoundation
import SwiftUI
import UIKit

/// Plays a Live Photo's clip over its photo, the way the Photos app does, then fades back to the
/// photo. It plays only while `isShown`, such as for the carousel's current page: once as it
/// shows, unless Reduce Motion is on, again each time `playCount` goes up, and over and over with
/// `loops`. Every play has sound, so a person finds a clip's sound without asking for it. The
/// sound follows the silent switch, and a call keeps it quiet.
struct MemoryLivePhotoMotion: View {
    let motionAssetID: UUID
    let context: MediaReadContext
    var playCount = 0
    var isShown = true
    var loops = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var player: AVPlayer?
    @State private var isPlaying = false
    /// The `playCount` last seen, so only a new request plays under Reduce Motion.
    @State private var seenPlayCount = 0

    /// Loads the clip's file, for the full-screen viewer.
    static func clip(for motionAssetID: UUID, context: MediaReadContext) -> @Sendable () async throws -> URL {
        {
            guard let cache = VideoFileCache.shared else { throw VideoFileCacheError.unavailable }
            return try await cache.fileURL(for: motionAssetID, context: context, priority: .playback)
        }
    }

    private struct Request: Equatable {
        let motionAssetID: UUID
        let playCount: Int
        let isShown: Bool
    }

    var body: some View {
        MemoryLivePhotoPlayerLayer(player: player)
            .opacity(isPlaying ? 1 : 0)
            .animation(PaeoniaMotion.stateChange, value: isPlaying)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .task(id: Request(motionAssetID: motionAssetID, playCount: playCount, isShown: isShown)) { await play() }
    }

    private func play() async {
        let isRequested = playCount != seenPlayCount
        seenPlayCount = playCount
        guard isShown, isRequested || loops || !reduceMotion,
              let url = try? await VideoFileCache.shared?.fileURL(
                for: motionAssetID, context: context, priority: .playback
              )
        else { return }
        let clip = AVURLAsset(url: url)
        // A clip that cannot play ends here instead of leaving the player over the photo.
        guard let (duration, isPlayable) = try? await clip.load(.duration, .isPlayable),
              isPlayable, duration.isNumeric, duration > .zero, !Task.isCancelled
        else { return }
        // Each play has its own player, so a play cut short by a newer one never touches it.
        let player = AVPlayer(playerItem: AVPlayerItem(asset: clip))
        player.isMuted = PaeoniaAudioSession.isCallActive
        if !player.isMuted { PaeoniaAudioSession.useAmbient() }
        player.allowsExternalPlayback = false
        player.preventsDisplaySleepDuringVideoPlayback = false
        self.player = player
        repeat {
            _ = await player.seek(to: .zero)
            guard !Task.isCancelled, player.currentItem?.status != .failed else { break }
            player.play()
            isPlaying = true
            await Self.waitForEnd(of: player, duration: duration)
        } while loops && !Task.isCancelled && player.currentItem?.status != .failed
        player.pause()
        guard self.player === player else { return }
        isPlaying = false
        // The last frame stays while the player fades out, so the photo does not snap back.
        try? await Task.sleep(for: .milliseconds(400))
        if self.player === player { self.player = nil }
    }

    /// Until the clip has played to its end, where the player pauses. A clip that fails ends at
    /// once and one that stalls after twice its length, so the player never stays over the photo.
    private static func waitForEnd(of player: AVPlayer, duration: CMTime) async {
        let limit = ContinuousClock.now + .seconds(duration.seconds * 2 + 1)
        try? await Task.sleep(for: .milliseconds(100))
        while !Task.isCancelled, ContinuousClock.now < limit, player.currentItem?.status != .failed,
              player.rate > 0 || player.currentTime() == .zero {
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}

private struct MemoryLivePhotoPlayerLayer: UIViewRepresentable {
    let player: AVPlayer?

    func makeUIView(context _: Context) -> PlayerView {
        let view = PlayerView()
        view.playerLayer.videoGravity = .resizeAspectFill
        // A filling clip reaches past the photo's edge, out from under the fade over it.
        view.clipsToBounds = true
        view.playerLayer.player = player
        return view
    }

    func updateUIView(_ view: PlayerView, context _: Context) {
        view.playerLayer.player = player
    }

    final class PlayerView: UIView {
        override static var layerClass: AnyClass { AVPlayerLayer.self }

        var playerLayer: AVPlayerLayer {
            // swiftlint:disable:next force_cast
            layer as! AVPlayerLayer
        }
    }
}

/// Marks a Live Photo. A tap plays it again.
struct MemoryLivePhotoBadge: View {
    let play: () -> Void

    var body: some View {
        Button(action: play) {
            Label {
                Text(.memoriesLivePhotoBadge)
            } icon: {
                Image(systemName: "livephoto")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, PaeoniaSpacing.space8)
            .padding(.vertical, PaeoniaSpacing.space4)
            .background(.black.opacity(0.35), in: .capsule)
        }
        .buttonStyle(.paeoniaPressableIcon)
        // The photo carries the same play as a VoiceOver action.
        .accessibilityHidden(true)
    }
}
