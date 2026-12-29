import AVFoundation
import Foundation
import Observation
import SwiftUI
import UIKit

/// Plays a short voice answer with a simple progress scrubber. No autoplay and no
/// lock-screen metadata, so playback only starts on an explicit tap. Only one clip plays
/// at a time: starting one pauses the other.
@Observable
final class DailyVoicePlayer {
    private(set) var isPlaying = false
    private(set) var progress: Double = 0
    private(set) var duration: TimeInterval = 0

    /// How close to the end a stopped player must be to count as finished. The progress
    /// tick runs every 100 ms, so the last sample can be a little short of the end.
    private static let endTolerance: TimeInterval = 0.25
    /// The player that is playing now, so starting another one can pause it.
    private static weak var current: DailyVoicePlayer?

    private var player: AVAudioPlayer?
    private var pendingData: Data?
    private var tickTask: Task<Void, Never>?
    private var headphonesTask: Task<Void, Never>?

    var isLoaded: Bool { player != nil || pendingData != nil }

    /// Keeps audio bytes ready without initializing `AVAudioPlayer` / CoreAudio buffers on the
    /// main thread while voice bubbles scroll into view. The player is built lazily on Play.
    func stage(data: Data, fallbackDuration: TimeInterval) {
        stop()
        pendingData = data
        duration = fallbackDuration
    }

    /// Builds the player from the bytes, so the duration is known straight away and no
    /// file is written. Returns false when the bytes are not playable audio.
    func load(data: Data) -> Bool {
        stop()
        do {
            let player = try AVAudioPlayer(data: data, fileTypeHint: AVFileType.m4a.rawValue)
            player.prepareToPlay()
            self.player = player
            duration = player.duration
            return true
        } catch {
            return false
        }
    }

    func togglePlay() {
        if player?.isPlaying == true {
            pause()
        } else {
            // Activate the session and materialize any staged player off the main thread, then start.
            let staged = player == nil ? pendingData : nil
            Task { @MainActor [weak self] in
                let builtPlayer: AVAudioPlayer?
                if let staged {
                    async let session: Void = DailyVoiceAudioSession.configureForPlayback()
                    builtPlayer = await Self.preparePlayerOffMain(data: staged)
                    await session
                } else {
                    await DailyVoiceAudioSession.configureForPlayback()
                    builtPlayer = nil
                }
                // The view may have gone, or the clip been stopped, while the session
                // activated. Nobody will play, so release it again. A clip that is
                // already playing keeps the session it has.
                guard let self else {
                    DailyVoiceAudioSession.deactivate()
                    return
                }
                if self.player == nil, let builtPlayer, self.pendingData == staged {
                    self.player = builtPlayer
                    self.duration = builtPlayer.duration
                }
                guard let player else {
                    DailyVoiceAudioSession.deactivate()
                    return
                }
                guard !player.isPlaying else { return }
                // Handing over from another clip keeps the session, so the music app
                // is not told to resume in between.
                if let other = Self.current, other !== self {
                    other.halt(releasingSession: false)
                }
                Self.current = self
                progress = duration > 0 ? player.currentTime / duration : 0
                player.play()
                isPlaying = true
                startTicking()
                pauseWhenHeadphonesLeave()
            }
        }
    }

    @concurrent
    private nonisolated static func preparePlayerOffMain(data: Data) async -> AVAudioPlayer? {
        guard let player = try? AVAudioPlayer(data: data, fileTypeHint: AVFileType.m4a.rawValue) else {
            return nil
        }
        player.prepareToPlay()
        return player
    }

    func pause() {
        halt(releasingSession: true)
    }

    /// Stops playback, rewinds, and drops the loaded audio.
    func stop() {
        halt(releasingSession: true)
        player?.currentTime = 0
        player = nil
        pendingData = nil
        duration = 0
        progress = 0
    }

    func seek(to fraction: Double) {
        guard let player, duration > 0 else { return }
        player.currentTime = fraction * duration
        progress = fraction
    }

    /// Pauses in place. Releasing the session lets the user's music resume, but only
    /// when this player was the one playing.
    private func halt(releasingSession: Bool) {
        let wasPlaying = isPlaying
        player?.pause()
        isPlaying = false
        tickTask?.cancel()
        tickTask = nil
        headphonesTask?.cancel()
        headphonesTask = nil
        if Self.current === self {
            Self.current = nil
        }
        if releasingSession, wasPlaying {
            DailyVoiceAudioSession.deactivate()
        }
    }

    /// A private clip must not go on out loud when the headphones come out or lose the connection.
    /// iOS pauses `AVPlayer` then, but not `AVAudioPlayer`.
    private func pauseWhenHeadphonesLeave() {
        headphonesTask?.cancel()
        let lost = AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue
        let changes = NotificationCenter.default.notifications(named: AVAudioSession.routeChangeNotification)
            .map { $0.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt }
        headphonesTask = Task { @MainActor [weak self] in
            for await reason in changes where reason == lost {
                guard !Task.isCancelled else { return }
                self?.pause()
            }
        }
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { @MainActor [weak self] in
            var lastTime: TimeInterval = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard !Task.isCancelled, let self, let player else { return }
                if player.isPlaying {
                    lastTime = player.currentTime
                    progress = duration > 0 ? lastTime / duration : 0
                } else {
                    playbackStopped(at: max(lastTime, player.currentTime))
                    return
                }
            }
        }
    }

    /// The player stopped by itself. Either the clip ran to the end, or the system
    /// paused it (a phone call, Siri). Only a finished clip rewinds, so an interrupted
    /// one resumes where it was.
    private func playbackStopped(at time: TimeInterval) {
        halt(releasingSession: true)
        if duration > 0, time >= duration - Self.endTolerance {
            player?.currentTime = 0
            progress = 0
        } else {
            progress = duration > 0 ? time / duration : 0
        }
    }
}

/// Where a playback view gets its audio: a local staged file (the composer preview)
/// or a revealed answer's media asset (downloaded and cached).
enum DailyVoiceSource: Equatable {
    case data(Data)
    case mediaAsset(UUID, context: MediaReadContext)
}

/// Tap-to-play voice playback with a scrubber and a running time. Used both for the
/// composer preview (local bytes) and the revealed answer (downloaded bytes).
struct DailyVoicePlaybackView: View {
    let source: DailyVoiceSource
    var fallbackDurationMs: Int?

    @Environment(\.dailyAnswerComposerColors) private var colors
    @Environment(\.threadChatMenu) private var threadChatMenu
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .title) private var iconSize: CGFloat = 40
    @State private var player = DailyVoicePlayer()
    @State private var loadState = LoadState.loading
    @State private var attempt = 0

    private enum LoadState {
        case loading
        case loaded
        case failed
    }

    /// Reloads when the source changes or the user taps Try again.
    private struct LoadRequest: Equatable {
        let source: DailyVoiceSource
        let attempt: Int
    }

    var body: some View {
        Group {
            if loadState == .failed {
                failedContent
            } else {
                playerContent
            }
        }
        .padding(PaeoniaSpacing.space12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.control)
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.inside, style: .continuous))
        .task(id: LoadRequest(source: source, attempt: attempt)) { await load() }
        .onDisappear { player.stop() }
    }

    @ViewBuilder
    private var playerContent: some View {
        // At accessibility text sizes the time moves under the slider, so the slider
        // keeps enough width to drag.
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            HStack(spacing: PaeoniaSpacing.space12) {
                playButton
                slider
                if !dynamicTypeSize.isAccessibilitySize {
                    timeText
                }
            }
            if dynamicTypeSize.isAccessibilitySize {
                timeText
            }
        }
    }

    private var failedContent: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            Text(.dailyChallengeVoiceLoadFailed)
                .font(PaeoniaTypography.caption)
                .foregroundStyle(colors.secondary)
                .fixedSize(horizontal: false, vertical: true)

            Button {
                guard threadChatMenu?.isPresented != true else { return }
                attempt += 1
            } label: {
                Text(.dailyChallengeVoiceRetry)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.paeoniaPressableIcon)
            .foregroundStyle(colors.accent)
        }
    }

    private var playButton: some View {
        Button {
            guard threadChatMenu?.isPresented != true else { return }
            player.togglePlay()
        } label: {
            Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                .font(.system(size: iconSize))
                .foregroundStyle(colors.accent)
                .opacity(isDownloading ? 0 : 1)
        }
        .buttonStyle(.paeoniaPressableIcon)
        .disabled(!player.isLoaded)
        .overlay {
            if isDownloading {
                ProgressView()
            }
        }
        .accessibilityLabel(Text(player.isPlaying ? .dailyChallengeVoicePause : .dailyChallengeVoicePlay))
    }

    private var slider: some View {
        Slider(
            value: Binding(
                get: { player.progress },
                set: { player.seek(to: $0) }
            )
        )
        .tint(colors.accent)
        .disabled(!player.isLoaded)
        .accessibilityLabel(Text(.dailyChallengeVoicePosition))
        .accessibilityValue(Text(.dailyChallengeVoiceTimeOfTotal(voiceClock(currentSeconds), voiceClock(totalSeconds))))
    }

    /// The slider already speaks the time, so VoiceOver skips this label.
    private var timeText: some View {
        Text(verbatim: "\(voiceClock(currentSeconds)) / \(voiceClock(totalSeconds))")
            .font(PaeoniaTypography.caption.monospacedDigit())
            .foregroundStyle(colors.secondary)
            .accessibilityHidden(true)
    }

    /// Recordings that already played once this session load from the phone in a
    /// moment, so they skip the spinner. Otherwise every rebuild of a chat row would
    /// flash it.
    private static var loadedAssetIDs = Set<UUID>()

    /// Cleared on privacy purge so asset identifiers from a previous account or couple
    /// do not remain in memory.
    static func clearLoadedAssetIDs() {
        loadedAssetIDs.removeAll()
    }

    private var isDownloading: Bool {
        if case let .mediaAsset(id, context) = source {
            let key = context.cacheKey(for: id)?.id
            return loadState == .loading && !(key.map { Self.loadedAssetIDs.contains($0) } ?? false)
        }
        return false
    }

    private var totalSeconds: TimeInterval {
        player.duration > 0 ? player.duration : Double(fallbackDurationMs ?? 0) / 1_000
    }

    private var currentSeconds: TimeInterval {
        player.duration > 0 ? player.progress * player.duration : 0
    }

    private func load() async {
        loadState = .loading
        let data: Data?
        switch source {
        case let .data(bytes):
            data = bytes
        case let .mediaAsset(id, context):
            data = await DailyAnswerMediaImageService.shared?.imageData(for: id, context: context)
        }

        // The view left or the source changed while downloading. The next load owns the state.
        guard !Task.isCancelled else { return }

        guard let data, !data.isEmpty else {
            loadState = .failed
            return
        }
        if let fallbackDurationMs, fallbackDurationMs > 0 {
            player.stage(data: data, fallbackDuration: Double(fallbackDurationMs) / 1_000)
        } else if !player.load(data: data) {
            loadState = .failed
            return
        }
        loadState = .loaded
        if case let .mediaAsset(id, context) = source, let key = context.cacheKey(for: id) {
            Self.loadedAssetIDs.insert(key.id)
        }
    }
}

/// A small red dot that pulses while the microphone is on. It stays still under
/// Reduce Motion.
struct RecordingDot: View {
    @ScaledMetric(relativeTo: .body) private var size: CGFloat = 8

    var body: some View {
        Circle()
            .fill(.paeoniaRecording)
            .frame(width: size, height: size)
            .paeoniaPulse(minimumOpacity: 0.5, duration: 0.8)
            .accessibilityHidden(true)
    }
}

/// Formats seconds as minutes and seconds, such as "0:12".
func voiceClock(_ seconds: TimeInterval) -> String {
    Duration.seconds(seconds).formatted(.time(pattern: .minuteSecond(padMinuteToLength: 1)))
}
