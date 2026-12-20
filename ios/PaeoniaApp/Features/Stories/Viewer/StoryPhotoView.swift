import SwiftUI
import UIKit

/// A story photo at full size. One close to the screen's shape fills it, and any other fits
/// over a blurred copy of itself (`MediaFit`). Uses the memory photo download and
/// cache, since a story photo is stored the same way. A failed photo retries on tap.
struct StoryPhotoView: View {
    let media: Story.DisplayMedia
    private var mediaAssetID: UUID { media.reference.assetID }
    private var context: MediaReadContext { media.context }
    /// Called once the photo shows, so the viewer only starts its timer then.
    var onLoaded: () -> Void = {}

    @Environment(\.attachmentImageProvider) private var attachmentImageProvider
    @State private var load = ImageLoad<UUID>.loading
    @State private var frameSize = CGSize.zero
    @State private var retry = 0

    private struct Request: Equatable {
        let assetID: UUID
        let retry: Int
    }

    /// The longest side a story photo is decoded at for the screen.
    static let maxPixelSize = 2_048

    init(media: Story.DisplayMedia, onLoaded: @escaping () -> Void = {}) {
        self.media = media
        self.onLoaded = onLoaded
        if let cached = MemoryImageDecoding.cachedImage(
            for: mediaAssetID, context: context, maxPixelSize: Self.maxPixelSize
        ) {
            _load = State(initialValue: .loaded(mediaAssetID, cached))
        }
    }

    var body: some View {
        ZStack {
            if let image = load.image(for: mediaAssetID) {
                // In an overlay, so a photo that fills and overflows its frame never widens the story.
                Color.clear
                    .overlay {
                        Image(uiImage: image)
                            .resizable()
                            .aspectRatio(contentMode: MediaFit.fills(image.size, in: frameSize) ? .fill : .fit)
                    }
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onAppear(perform: onLoaded)
            } else if load.hasFailed(for: mediaAssetID) {
                StoryMediaRetry(message: .storiesViewerPhotoFailed) { retry += 1 }
            } else {
                PaeoniaLoadingState { ProgressView().tint(.white) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { frameSize = $0 }
        // The same photo, blurred, fills the space the photo leaves around it.
        // Skip the full-screen Gaussian blur entirely when the photo already fills the frame.
        .background {
            if let image = load.image(for: mediaAssetID),
               !MediaFit.fills(image.size, in: frameSize) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .blur(radius: 40)
                    .opacity(0.6)
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .task(id: Request(assetID: mediaAssetID, retry: retry)) { await loadPhoto() }
    }

    private func loadPhoto() async {
        if load.image(for: mediaAssetID) != nil { return }
        if let cached = MemoryImageDecoding.cachedImage(
            for: mediaAssetID, context: context, maxPixelSize: Self.maxPixelSize
        ) {
            load = .loaded(mediaAssetID, cached)
            return
        }
        load = .loading
        let decoded: UIImage?
        if let attachmentImageProvider {
            let data = await attachmentImageProvider.imageData(for: mediaAssetID, context: context)
            decoded = if let data {
                await MemoryImageDecoding.downsample(data, maxPixelSize: Self.maxPixelSize)
            } else { nil }
        } else {
            decoded = await Self.download(media)
        }
        guard !Task.isCancelled else { return }
        // A downloaded photo fades in over the spinner. A cached one shows at once above.
        withAnimation(PaeoniaMotion.stateChange) {
            load = ImageLoad(decoded, for: mediaAssetID)
        }
    }

    /// Downloads the photo and keeps it decoded in the cache `init` seeds from, so the
    /// viewer can get the next story ready before it shows. Nil when it failed or was cancelled.
    static func download(_ media: Story.DisplayMedia) async -> UIImage? {
        guard case let .photo(mediaAssetID) = media.reference else { return nil }
        let context = media.context
        guard let key = context.cacheKey(for: mediaAssetID), key.id == media.cacheID else { return nil }
        let generation = MemoryImageDecoding.generation
        guard let data = await MemoryMediaImageProviderFactory.shared?.imageData(
                for: mediaAssetID, context: context
              ),
              let decoded = await MemoryImageDecoding.downsample(data, maxPixelSize: maxPixelSize),
              !Task.isCancelled, key == context.cacheKey(for: mediaAssetID)
        else { return nil }
        MemoryImageDecoding.store(
            decoded, for: mediaAssetID, context: context, maxPixelSize: maxPixelSize, generation: generation
        )
        return decoded
    }
}

extension Story.DisplayMedia {
    /// Downloads a story ahead of time, so a tap forward finds it ready instead of a spinner.
    @MainActor func warm() async {
        guard isCurrent else { return }
        if reference.isVideo {
            _ = try? await VideoFileCache.shared?.fileURL(
                for: reference.assetID, context: context, priority: .poster
            )
        } else if MemoryImageDecoding.cachedImage(
            for: reference.assetID, context: context, maxPixelSize: StoryPhotoView.maxPixelSize
        ) == nil {
            _ = await StoryPhotoView.download(self)
        }
    }
}
