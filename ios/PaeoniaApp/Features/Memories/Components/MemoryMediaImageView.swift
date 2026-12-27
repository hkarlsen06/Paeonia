import SwiftUI
import UIKit

extension PaeoniaImageViewerItem {
    /// A full-screen page that loads the full-resolution photo itself. `loadingPreview` is only a
    /// thumbnail, which looks soft when zoomed.
    init(
        memoryPhoto mediaAssetID: UUID, motionAssetID: UUID?, context: MediaReadContext, accessibilityText: String?,
        loadingPreview: UIImage?, provider: (any MemoryMediaImageProviding)?
    ) {
        self.init(
            id: mediaAssetID, loadingPreview: loadingPreview,
            accessibilityText: PhotoDescription.label(accessibilityText),
            saveDataLoader: { await provider?.imageData(for: mediaAssetID, context: context) },
            livePhotoClip: motionAssetID.map { MemoryLivePhotoMotion.clip(for: $0, context: context) },
            imageLoader: {
                guard let data = await provider?.imageData(for: mediaAssetID, context: context) else { return nil }
                return await MemoryImageDecoding.downsample(
                    data, maxPixelSize: MemoryImageDecoding.fullScreenMaxPixelSize
                )
            }
        )
    }
}

extension EnvironmentValues {
    /// An offline scene can supply its own attachments without giving the scene an account.
    @Entry var attachmentImageProvider: (any MemoryMediaImageProviding)?
}

/// Which picture to load, and how many times it has been tried again.
private struct MemoryMediaLoadKey: Equatable {
    let id: UUID?
    let retries: Int
}

/// Loads and shows a memory photo. Fetches a signed download once, decodes it at display
/// size off the main actor, and keeps the result in `MemoryImageDecoding`'s cache so a
/// card that scrolls back into view shows its photo right away. Shows a quiet placeholder
/// while loading or if it can't be fetched, and a tap on the failed state tries again. The
/// surface rectangle owns the size so a `scaledToFill` photo crops within these bounds
/// rather than widening its container (same approach as `DailyAnswerImageView`).
/// A video shows its first frame with `VideoBadge`, and a tap plays it full screen. A Live
/// Photo's clip plays once when the photo shows, and again from its badge.
struct MemoryMediaImageView: View {
    let media: MediaReference?
    let context: MediaReadContext
    let motionAssetID: UUID?
    /// False for a carousel page that is not showing, so its Live Photo waits to play.
    let isShown: Bool
    let accessibilityText: String?
    let provider: (any MemoryMediaImageProviding)?
    let height: CGFloat
    let cornerRadius: CGFloat
    /// Shows a photo whole over a blurred copy of itself when filling the frame would crop away
    /// much of it (`MediaFit`), such as a wide photo in a tall frame, as a story does.
    let letterboxes: Bool
    /// How far the Live and video badges sit from the frame's edges.
    let badgeInsets: EdgeInsets
    let allowsViewing: Bool
    let onTapImage: ((UUID, UIImage) -> Void)?

    @State private var load = ImageLoad<UUID?>.loading
    @State private var retries = 0
    @State private var imageViewerSelection: PaeoniaImageViewerSelection?
    @State private var motionPlays = 0

    init(
        media: MediaReference?,
        context: MediaReadContext,
        motionAssetID: UUID? = nil,
        isShown: Bool = true,
        accessibilityText: String? = nil,
        provider: (any MemoryMediaImageProviding)? = MemoryMediaImageService.shared,
        height: CGFloat = 240,
        cornerRadius: CGFloat = PaeoniaRadius.radius16,
        letterboxes: Bool = false,
        badgeInsets: EdgeInsets = EdgeInsets(
            top: PaeoniaSpacing.space8, leading: PaeoniaSpacing.space8,
            bottom: PaeoniaSpacing.space8, trailing: PaeoniaSpacing.space8
        ),
        allowsViewing: Bool = true,
        onTapImage: ((UUID, UIImage) -> Void)? = nil
    ) {
        self.media = media
        self.context = media?.isVideo == true ? context.video : context
        self.motionAssetID = motionAssetID
        self.isShown = isShown
        self.accessibilityText = accessibilityText
        self.provider = provider
        self.height = height
        self.cornerRadius = cornerRadius
        self.letterboxes = letterboxes
        self.badgeInsets = badgeInsets
        self.allowsViewing = allowsViewing
        self.onTapImage = onTapImage

        // Seed from the cache so a cached photo is in the very first frame, with no placeholder.
        if let mediaAssetID = media?.assetID,
           let cached = MemoryImageDecoding.cachedImage(
               for: mediaAssetID, context: self.context,
               maxPixelSize: MemoryImageDecoding.maxPixelSize(forHeight: height)
           ) {
            _load = State(initialValue: .loaded(self.context.cacheKey(for: mediaAssetID)?.id, cached))
        }
    }

    var body: some View {
        imageSurface
            .accessibilityLabel(accessibilityLabel)
            .overlay(alignment: .topLeading) {
                if motionAssetID != nil, image != nil {
                    MemoryLivePhotoBadge { motionPlays += 1 }
                        .padding(badgeInsets)
                }
            }
            // VoiceOver reads the photo as one element, so the badge's play is one of its actions.
            .accessibilityActions {
                if motionAssetID != nil, image != nil {
                    Button { motionPlays += 1 } label: { Text(.memoriesLivePhotoPlay) }
                }
            }
            .paeoniaImageViewer(selection: $imageViewerSelection)
    }

    private var accessibilityLabel: Text {
        guard isVideo else { return Text(verbatim: PhotoDescription.label(accessibilityText)) }
        return Text(verbatim: VideoBadge.accessibilityLabel(
            durationMs: videoDurationMs,
            description: accessibilityText
        ))
    }

    private var mediaAssetID: UUID? { media?.assetID }
    private var isVideo: Bool { media?.isVideo ?? false }
    private var videoDurationMs: Int? { media?.videoDurationMs }

    private var loadID: UUID? { mediaAssetID.flatMap { context.cacheKey(for: $0)?.id ?? $0 } }
    private var image: UIImage? { load.image(for: loadID) }
    private var didFail: Bool { load.hasFailed(for: loadID) }

    private var maxPixelSize: Int {
        MemoryImageDecoding.maxPixelSize(forHeight: height)
    }

    @ViewBuilder
    private var imageSurface: some View {
        if allowsViewing {
            // The button trait is conditional (not while the photo loads), which the rule can't see.
            // swiftlint:disable:next accessibility_trait_for_button
            baseImageSurface
                .contentShape(imageShape)
                .onTapGesture { handleTap() }
                .accessibilityAddTraits(image != nil || didFail ? .isButton : [])
                .accessibilityHint(didFail ? Text(.memoriesPhotoRetryHint) : Text(verbatim: ""))
        } else {
            baseImageSurface
        }
    }

    private var baseImageSurface: some View {
        imageShape
            .fill(.paeoniaSurfaceSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay { content }
            // On the frame, not the photo: a filled photo reaches past the visible corner.
            .overlay(alignment: .bottomLeading) {
                if isVideo, image != nil {
                    VideoBadge(durationMs: videoDurationMs)
                        .padding(badgeInsets)
                        .accessibilityHidden(true)
                }
            }

            .clipShape(imageShape)
            // The loaded photo (or the failure glyph) fades in over the quiet
            // placeholder instead of snapping into the frame when the download lands.
            .animation(PaeoniaMotion.stateChange, value: image != nil)
            .animation(PaeoniaMotion.stateChange, value: didFail)
            .task(id: MemoryMediaLoadKey(id: loadID, retries: retries)) { await loadPhoto() }
            .task(id: didFail) {
                guard didFail, mediaAssetID != nil else { return }
                // A picture that could not be downloaded is tried again when the phone is back online
                // or the app comes back, as in a chat.
                for await _ in NetworkReconnectSignal.shared.reconnects() {
                    guard !Task.isCancelled else { return }
                    retries += 1
                    return
                }
            }
    }

    private var imageShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
    }

    @ViewBuilder
    private var content: some View {
        if let image {
            GeometryReader { frame in
                if letterboxes, !MediaFit.fills(image.size, in: frame.size) {
                    photo(image)
                        .scaledToFit()
                        .frame(width: frame.size.width, height: frame.size.height)
                        .background {
                            Image(uiImage: image)
                                .resizable()
                                .scaledToFill()
                                .blur(radius: 40, opaque: true)
                                .overlay(Color.paeoniaBackgroundPrimary.paeoniaShade(.medium))
                                .accessibilityHidden(true)
                        }
                } else {
                    photo(image)
                        .scaledToFill()
                        .frame(width: frame.size.width, height: frame.size.height)
                }
            }
            .accessibilityHidden(true)
        } else if didFail {
            Image(systemName: isVideo ? "video" : "photo")
                // Follows the frame, or a small one such as the Stories row's circle cuts it off.
                .font(.system(size: min(34, height * 0.4)))
                .foregroundStyle(.paeoniaTextTertiary)
                .accessibilityHidden(true)
        }
    }

    /// The photo with its Live Photo clip over it, so the clip covers the photo however it is fitted.
    private func photo(_ image: UIImage) -> some View {
        Image(uiImage: image)
            .resizable()
            .accessibilityHidden(true)
            .overlay {
                if let motionAssetID {
                    MemoryLivePhotoMotion(
                        motionAssetID: motionAssetID, context: context, playCount: motionPlays, isShown: isShown
                    )
                }
            }
    }

    private func loadPhoto() async {
        guard image == nil else { return }

        guard let mediaAssetID, let provider else {
            load = .failed(loadID)
            return
        }

        // Covers a reused view whose asset changed to one that is already decoded.
        if let cached = MemoryImageDecoding.cachedImage(
            for: mediaAssetID, context: context, maxPixelSize: maxPixelSize
        ) {
            load = .loaded(loadID, cached)
            return
        }

        load = .loading
        let generation = MemoryImageDecoding.generation
        var decoded: UIImage?
        if isVideo {
            decoded = await VideoPoster.image(
                forMediaAsset: mediaAssetID, context: context, maxPixelSize: CGFloat(maxPixelSize)
            )
        } else if let data = await provider.imageData(for: mediaAssetID, context: context) {
            decoded = await MemoryImageDecoding.downsample(data, maxPixelSize: maxPixelSize)
        }
        if let decoded {
            MemoryImageDecoding.store(
                decoded, for: mediaAssetID, context: context, maxPixelSize: maxPixelSize, generation: generation
            )
        }

        // A cancelled load (the view moved to another asset or went away) must not
        // report a failure or overwrite newer state.
        guard !Task.isCancelled else { return }
        load = ImageLoad(decoded, for: loadID)
    }

    private func handleTap() {
        if isVideo, let mediaAssetID, image != nil {
            let video = PaeoniaImageViewerItem(id: mediaAssetID.uuidString, accessibilityText: accessibilityText) {
                guard let cache = VideoFileCache.shared else { throw VideoFileCacheError.unavailable }
                return PaeoniaVideoFile(
                    url: try await cache.fileURL(for: mediaAssetID, context: context, priority: .playback),
                    mediaAssetID: mediaAssetID
                )
            }
            imageViewerSelection = PaeoniaImageViewerSelection(items: [video], initialItemID: video.id)
        } else if let mediaAssetID, let image {
            presentImageViewer(mediaAssetID: mediaAssetID, image: image)
        } else if didFail {
            Task { await loadPhoto() }
        }
    }

    private func presentImageViewer(mediaAssetID: UUID, image: UIImage) {
        if let onTapImage {
            onTapImage(mediaAssetID, image)
        } else if let provider {
            imageViewerSelection = PaeoniaImageViewerSelection(
                items: [
                    PaeoniaImageViewerItem(
                        memoryPhoto: mediaAssetID, motionAssetID: motionAssetID, context: context,
                        accessibilityText: accessibilityText, loadingPreview: image, provider: provider
                    ),
                ],
                initialItemID: mediaAssetID.uuidString
            )
        } else {
            imageViewerSelection = PaeoniaImageViewerSelection(
                items: [PaeoniaImageViewerItem(
                    id: mediaAssetID, image: image, accessibilityText: PhotoDescription.label(accessibilityText)
                )], initialItemID: mediaAssetID.uuidString
            )
        }
    }
}
