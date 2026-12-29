import AVFoundation
import Observation
import SwiftUI

/// Playback for the video page on screen. The page binds its player while it is the one
/// showing, as a page binds its scroll view to `PaeoniaImageZoomController`, so the
/// viewer's play button and slider always work the video the person sees.
@Observable
final class PaeoniaVideoTransport {
    private(set) var isAvailable = false
    /// Whether the person wants the video playing. It plays once the audio is set up.
    private(set) var isPlaying = false
    /// Seconds into the video.
    private(set) var position: Double = 0
    private(set) var duration: Double = 0
    /// Goes up with each use of the controls, so the viewer keeps them on screen a while longer.
    private(set) var touches = 0

    @ObservationIgnored private var player: AVPlayer?
    @ObservationIgnored private var timeObserver: Any?
    @ObservationIgnored private var endObserver: (any NSObjectProtocol)?
    @ObservationIgnored private var pauseObserver: NSKeyValueObservation?
    @ObservationIgnored private var holdsAudioSession = false
    @ObservationIgnored private var isScrubbing = false
    /// The audio is being set up, and the video plays after it. Until then it is still paused.
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var resumesAfterScrubbing = false

    /// Shows `player`'s controls and plays it.
    func bind(_ player: AVPlayer) {
        guard self.player !== player else { return }
        unbind()
        self.player = player
        timeObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
        // A video that played to its end pauses, and the play button starts it again.
        endObserver = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.didPlayToEndTimeNotification, object: player.currentItem, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.isPlaying = false }
        }
        // The system pauses the video for an alarm, a call or headphones that come out.
        pauseObserver = player.observe(\.timeControlStatus) { [weak self] player, _ in
            Task { @MainActor in
                guard let self, self.player === player, !self.isStarting, player.timeControlStatus == .paused
                else { return }
                self.isPlaying = false
            }
        }
        isAvailable = true
        refresh()
        play()
    }

    /// Pauses `player`, and hides the controls if they were its.
    func release(_ player: AVPlayer) {
        player.pause()
        guard self.player === player else { return }
        unbind()
        releaseAudioSession()
    }

    /// The viewer closed. Lets the person's music come back.
    func stop() {
        player?.pause()
        unbind()
        releaseAudioSession()
    }

    func togglePlayback() {
        touches += 1
        if isPlaying { pause() } else { play() }
    }

    func beginScrubbing() {
        guard let player, !isScrubbing else { return }
        touches += 1
        isScrubbing = true
        resumesAfterScrubbing = isPlaying
        player.pause()
        isPlaying = false
        isStarting = false
    }

    func scrub(to seconds: Double) {
        guard let player else { return }
        position = seconds
        player.seek(
            to: CMTime(seconds: seconds, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero
        )
    }

    func endScrubbing() {
        guard isScrubbing else { return }
        isScrubbing = false
        touches += 1
        if resumesAfterScrubbing { play() }
    }

    private func play() {
        guard let player else { return }
        isPlaying = true
        if duration > 0, position >= duration - 0.1 {
            position = 0
            player.seek(to: .zero)
        }
        holdsAudioSession = true
        isStarting = true
        Task {
            await DailyVoiceAudioSession.configureForVideoPlayback()
            guard self.player === player, isPlaying else { return }
            isStarting = false
            player.play()
        }
    }

    private func pause() {
        isPlaying = false
        isStarting = false
        player?.pause()
    }

    /// Runs as the video plays, starts or stops.
    private func refresh() {
        guard let player else { return }
        if let seconds = player.currentItem?.duration.seconds, seconds.isFinite { duration = seconds }
        let current = player.currentTime().seconds
        if !isScrubbing, current.isFinite { position = min(max(current, 0), duration) }
    }

    private func unbind() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        pauseObserver = nil
        player = nil
        isScrubbing = false
        isStarting = false
        isAvailable = false
        isPlaying = false
        position = 0
        duration = 0
    }

    private func releaseAudioSession() {
        guard holdsAudioSession else { return }
        holdsAudioSession = false
        DailyVoiceAudioSession.deactivate()
    }
}

/// The play button, the time and the position slider under a video in the full-screen viewer.
struct PaeoniaVideoTransportBar: View {
    let transport: PaeoniaVideoTransport

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: PaeoniaSpacing.space4) {
                    slider
                    HStack {
                        playButton
                        Spacer()
                        times
                    }
                }
            } else {
                HStack(spacing: PaeoniaSpacing.space8) {
                    playButton
                    slider
                    times
                }
            }
        }
        .font(PaeoniaTypography.caption.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.leading, PaeoniaSpacing.space4)
        .padding(.trailing, PaeoniaSpacing.space16)
        .padding(.vertical, PaeoniaSpacing.space4)
        .background(Capsule().fill(PaeoniaViewerStyle.controlBackground))
        .paeoniaReadableWidth()
    }

    private var playButton: some View {
        Button(action: transport.togglePlayback) {
            Image(systemName: transport.isPlaying ? "pause.fill" : "play.fill")
                .font(.title3)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.paeoniaPressableIcon)
        .accessibilityLabel(Text(transport.isPlaying ? .videoViewerPause : .videoViewerPlay))
        .accessibilityIdentifier("videoViewer.playPause")
    }

    private var slider: some View {
        Slider(
            value: Binding(get: { transport.position }, set: { transport.scrub(to: $0) }),
            in: 0...max(transport.duration, 0.01)
        ) {
            Text(.videoViewerPosition)
        } onEditingChanged: { editing in
            if editing { transport.beginScrubbing() } else { transport.endScrubbing() }
        }
        .tint(.white)
        .accessibilityValue(Text(.videoViewerPositionValue(
            Self.time(transport.position), Self.time(transport.duration)
        )))
        .accessibilityIdentifier("videoViewer.position")
    }

    private var times: some View {
        Text(.videoViewerPositionValue(Self.time(transport.position), Self.time(transport.duration)))
            .monospacedDigit()
            .fixedSize()
            .accessibilityHidden(true)
    }

    private static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: .minuteSecond))
    }
}
