import AVFoundation
import Observation

/// Lives while a video without controls should play, and says when iOS has paused it all the same. That
/// happens when the headphones come out, where only a tap goes on (`VideoPlayOnButton`), and during an
/// alarm or a call, where `InterruptionEnd` goes on by itself.
@Observable
final class VideoStandstill {
    private(set) var isStill = false

    @ObservationIgnored private var statusObserver: NSKeyValueObservation?
    @ObservationIgnored private var routeObserver: (any NSObjectProtocol)?

    init(of player: AVPlayer) {
        statusObserver = player.observe(\.timeControlStatus) { [weak self] player, _ in
            Task { @MainActor in self?.isStill = player.timeControlStatus == .paused }
        }
        let lost = AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        // Apple promises that `AVPlayer` pauses by itself then, but not in which audio sessions.
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main
        ) { [weak player] notification in
            guard notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt == lost else { return }
            MainActor.assumeIsolated { player?.pause() }
        }
    }

    isolated deinit {
        if let routeObserver { NotificationCenter.default.removeObserver(routeObserver) }
    }
}
