import AVFoundation
import SwiftUI

/// A video's local file, such as the sender's own copy or `VideoFileCache.fileURL(for:)`.
struct PaeoniaVideoFile: Sendable {
    let url: URL
    /// The uploaded video the file may come from in `VideoFileCache`. A file that stops
    /// playing partway leaves the cache, so Try again downloads it anew.
    var mediaAssetID: UUID?
}

/// A video's page in the full-screen viewer. It zooms like a photo, plays while it is the
/// page on screen, and hands its player to `transport` for the play button and the
/// position slider. The story viewer is the only other place a video plays. Lists show
/// posters.
struct PaeoniaVideoViewerPage: View {
    let accessibilityText: String?
    let loadFile: @Sendable () async throws -> PaeoniaVideoFile
    let isSelected: Bool
    let zoomControls: PaeoniaImageZoomController
    let transport: PaeoniaVideoTransport
    let onZoomStateChanged: (Bool) -> Void
    let onFailureChanged: (Bool) -> Void
    let onTap: () -> Void

    private struct VideoLoadKey: Equatable {
        let attempt: Int
        let isSelected: Bool
    }

    private enum Load {
        case loading
        case loaded(AVPlayer, size: CGSize)
        case failed(PaeoniaFailure)
    }

    @State private var load = Load.loading
    @State private var loadAttempt = 0
    /// The uploaded video on screen (`PaeoniaVideoFile.mediaAssetID`).
    @State private var loadedMediaAssetID: UUID?

    var body: some View {
        ZStack {
            switch load {
            case .loading:
                ProgressView()
                    .tint(.white.opacity(0.8))
                    .accessibilityLabel(Text(.videoViewerLoading))
            case let .loaded(player, size):
                PaeoniaZoomableMediaView(
                    content: .video(player, size: size),
                    isActive: isSelected,
                    controls: zoomControls,
                    onZoomStateChanged: onZoomStateChanged,
                    onTap: onTap
                )
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: VideoBadge.accessibilityLabel(
                    durationMs: nil, description: accessibilityText
                )))
                .accessibilityIdentifier("videoViewer.player")
            case let .failed(failure):
                failureView(failure)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityHidden(true, isEnabled: !isSelected)
        .contentShape(Rectangle())
        .task(id: VideoLoadKey(attempt: loadAttempt, isSelected: isSelected)) {
            guard isSelected else { return }
            if case let .loaded(player, _) = load {
                await watchForFailure(of: player)
            } else {
                await loadVideo()
            }
        }
        .onChange(of: isSelected) { _, _ in updatePlayback() }
        .onAppear(perform: updatePlayback)
        .onDisappear {
            if case let .loaded(player, _) = load { transport.release(player) }
        }
    }

    private func failureView(_ failure: PaeoniaFailure) -> some View {
        ScrollView {
            PaeoniaLoadFailureView(
                failure: failure,
                offlineMessage: .videoViewerLoadOffline,
                failedMessage: .videoViewerLoadFailed
            ) {
                Button(.commonTryAgain) { loadAttempt += 1 }
                    .buttonStyle(PaeoniaPrimaryButtonStyle())
                    .accessibilityIdentifier("videoViewer.retry")
            }
            .padding(PaeoniaSpacing.space16)
            .paeoniaReadableWidth()
        }
        .scrollIndicators(.hidden)
        .scrollBounceBehavior(.basedOnSize)
    }

    private var isFailed: Bool {
        if case .failed = load { true } else { false }
    }

    /// The page on screen plays. One the person swiped away from pauses where it was.
    private func updatePlayback() {
        guard case let .loaded(player, _) = load else { return }
        if isSelected {
            transport.bind(player)
        } else {
            transport.release(player)
        }
    }

    private func loadVideo() async {
        if case .loaded = load { return }
        setLoad(.loading)
        do {
            let file = try await loadFile()
            let asset = AVURLAsset(url: file.url)
            let size = try await Self.displaySize(of: asset)
            guard !Task.isCancelled else { return }
            guard let size else {
                setLoad(.failed(.other))
                return
            }
            let player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            setLoad(.loaded(player, size: size))
            loadedMediaAssetID = file.mediaAssetID
            updatePlayback()
            await watchForFailure(of: player)
        } catch {
            guard !Task.isCancelled else { return }
            setLoad(.failed(PaeoniaFailure(error)))
        }
    }

    /// A file that stops decoding partway shows the same failure as one that did not load.
    private func watchForFailure(of player: AVPlayer) async {
        if let playerItem = player.currentItem { await Self.untilFailed(playerItem) }
        guard !Task.isCancelled else { return }
        transport.release(player)
        if let loadedMediaAssetID {
            await VideoFileCache.shared?.evict(mediaAssetIDs: [loadedMediaAssetID])
        }
        setLoad(.failed(.other))
    }

    private func setLoad(_ newLoad: Load) {
        load = newLoad
        onFailureChanged(isFailed)
    }

    /// The picture's size as it shows, turned the way the camera held it. Nil for a file
    /// with no picture.
    private nonisolated static func displaySize(of asset: AVURLAsset) async throws -> CGSize? {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let (naturalSize, transform) = try await track.load(.naturalSize, .preferredTransform)
        let size = naturalSize.applying(transform)
        guard size.width != 0, size.height != 0 else { return nil }
        return CGSize(width: abs(size.width), height: abs(size.height))
    }

    /// Returns once `item` can't play on, or when the task is cancelled.
    private static func untilFailed(_ item: AVPlayerItem) async {
        let (failures, continuation) = AsyncStream<Void>.makeStream()
        let status = item.observe(\.status, options: [.initial, .new]) { item, _ in
            if item.status == .failed { continuation.yield() }
        }
        let failedToEnd = NotificationCenter.default.addObserver(
            forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: nil
        ) { _ in
            continuation.yield()
        }
        defer {
            status.invalidate()
            NotificationCenter.default.removeObserver(failedToEnd)
        }
        for await _ in failures { return }
    }
}
