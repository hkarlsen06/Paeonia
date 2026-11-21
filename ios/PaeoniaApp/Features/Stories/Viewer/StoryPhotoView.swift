import SwiftUI
import UIKit

/// A story photo at full size. One close to the screen's shape fills it, and any other fits
/// over a blurred copy of itself (`StoryMediaFit`). Uses the memory photo download and
/// cache, since a story photo is stored the same way. A failed photo retries on tap.
struct StoryPhotoView: View {
    let mediaAssetID: UUID
    /// Called once the photo shows, so the viewer only starts its timer then.
    var onLoaded: () -> Void = {}

    @State private var load = ImageLoad<UUID>.loading
    @State private var frameSize = CGSize.zero

    /// The longest side a story photo is decoded at for the screen.
    static let maxPixelSize = 2_048

    init(mediaAssetID: UUID, onLoaded: @escaping () -> Void = {}) {
        self.mediaAssetID = mediaAssetID
        self.onLoaded = onLoaded
        if let cached = MemoryImageDecoding.cachedImage(for: mediaAssetID, maxPixelSize: Self.maxPixelSize) {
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
                            .aspectRatio(contentMode: StoryMediaFit.fills(image.size, in: frameSize) ? .fill : .fit)
                    }
                    .clipped()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .onAppear(perform: onLoaded)
            } else if load.hasFailed(for: mediaAssetID) {
                Button {
                    Task { await loadPhoto() }
                } label: {
                    VStack(spacing: PaeoniaSpacing.space8) {
                        Image(systemName: "photo")
                            .font(.largeTitle)
                            .accessibilityHidden(true)
                        Text(.storiesViewerPhotoFailed)
                            .font(PaeoniaTypography.caption)
                    }
                    .foregroundStyle(.white.opacity(0.7))
                }
                .buttonStyle(.plain)
            } else {
                ProgressView()
                    .tint(.white)
                    .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onGeometryChange(for: CGSize.self) { $0.size } action: { frameSize = $0 }
        // The same photo, blurred, fills the space the photo leaves around it.
        .background {
            if let image = load.image(for: mediaAssetID) {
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
        .task(id: mediaAssetID) { await loadPhoto() }
    }

    private func loadPhoto() async {
        if load.image(for: mediaAssetID) != nil { return }
        if let cached = MemoryImageDecoding.cachedImage(for: mediaAssetID, maxPixelSize: Self.maxPixelSize) {
            load = .loaded(mediaAssetID, cached)
            return
        }
        load = .loading
        let decoded = await Self.download(mediaAssetID)
        guard !Task.isCancelled else { return }
        // A downloaded photo fades in over the spinner. A cached one shows at once above.
        withAnimation(PaeoniaMotion.stateChange) {
            load = ImageLoad(decoded, for: mediaAssetID)
        }
    }

    /// Downloads the photo and keeps it decoded in the cache `init` seeds from, so the
    /// viewer can get the next story ready before it shows. Nil when it failed or was cancelled.
    static func download(_ mediaAssetID: UUID) async -> UIImage? {
        let generation = MemoryImageDecoding.generation
        guard let data = await MemoryMediaImageProviderFactory.shared?.imageData(for: mediaAssetID),
              let decoded = await MemoryImageDecoding.downsample(data, maxPixelSize: maxPixelSize),
              !Task.isCancelled
        else { return nil }
        MemoryImageDecoding.store(decoded, for: mediaAssetID, maxPixelSize: maxPixelSize, generation: generation)
        return decoded
    }
}
