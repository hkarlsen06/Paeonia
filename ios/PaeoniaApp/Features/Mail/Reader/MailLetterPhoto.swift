import SwiftUI

/// Where a letter's photo is kept on this phone. It goes through the memory photo download
/// cache, since it is stored the same way, and the decoded image is kept at `maxPixelSize`.
nonisolated enum MailLetterPhotoCache {
    static let maxPixelSize = 2_048

    /// Removes the photos of letters that left this phone's lists.
    static func evict(_ mediaAssetIDs: [UUID]) async {
        await MemoryMediaImageService.shared?.evict(mediaAssetIDs: mediaAssetIDs)
        for mediaAssetID in mediaAssetIDs {
            MemoryImageDecoding.remove(mediaAssetID)
        }
    }
}

/// The photo in a letter. A tap opens it full screen, and a failed photo retries on tap.
struct MailLetterPhoto: View {
    let mediaAssetID: UUID
    let context: MediaReadContext
    @Environment(\.attachmentImageProvider) private var attachmentImageProvider
    @State private var load = ImageLoad<UUID>.loading
    @State private var viewerSelection: PaeoniaImageViewerSelection?

    var body: some View {
        ZStack {
            if let image = load.image(for: mediaAssetID) {
                Button {
                    showFullScreen(image)
                } label: {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFit()
                }
                .buttonStyle(.paeoniaPressableCard)
                .accessibilityLabel(Text(.mailReaderPhoto))
                .accessibilityIdentifier("mail.reader.photo")
            } else if load.hasFailed(for: mediaAssetID) {
                Button {
                    Task { await loadPhoto() }
                } label: {
                    Label {
                        Text(.storiesViewerPhotoFailed)
                    } icon: {
                        Image(systemName: "photo")
                    }
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .frame(maxWidth: .infinity, minHeight: 160)
                }
                .buttonStyle(.paeoniaPressableRow)
            } else {
                PaeoniaLoadingState { ProgressView() }
                    .frame(maxWidth: .infinity, minHeight: 160)
            }
        }
        // Until the photo is here, its place is dark on the paper too.
        .background(.paeoniaSurfacePrimary)
        .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius8, style: .continuous))
        .task(id: mediaAssetID) { await loadPhoto() }
        .paeoniaImageViewer(selection: $viewerSelection)
    }

    /// The viewer loads the full photo itself, since `image` is decoded smaller and looks soft when zoomed.
    private func showFullScreen(_ image: UIImage) {
        let mediaAssetID = mediaAssetID
        let description = String(localized: .mailReaderPhoto)
        let item = if let provider = attachmentImageProvider ?? MemoryMediaImageService.shared {
            PaeoniaImageViewerItem(id: mediaAssetID, loadingPreview: image, accessibilityText: description) {
                guard let data = await provider.imageData(for: mediaAssetID, context: context) else { return nil }
                return await MemoryImageDecoding.downsample(
                    data, maxPixelSize: MemoryImageDecoding.fullScreenMaxPixelSize
                )
            }
        } else {
            PaeoniaImageViewerItem(id: mediaAssetID, image: image, accessibilityText: description)
        }
        viewerSelection = PaeoniaImageViewerSelection(items: [item], initialItemID: mediaAssetID.uuidString)
    }

    private func loadPhoto() async {
        if load.image(for: mediaAssetID) != nil { return }
        if let cached = MemoryImageDecoding.cachedImage(
            for: mediaAssetID, context: context, maxPixelSize: MailLetterPhotoCache.maxPixelSize
        ) {
            load = .loaded(mediaAssetID, cached)
            return
        }
        load = .loading
        let generation = MemoryImageDecoding.generation
        var decoded: UIImage?
        let provider = attachmentImageProvider ?? MemoryMediaImageService.shared
        if let data = await provider?.imageData(for: mediaAssetID, context: context) {
            decoded = await MemoryImageDecoding.downsample(data, maxPixelSize: MailLetterPhotoCache.maxPixelSize)
        }
        guard !Task.isCancelled else { return }
        if let decoded, attachmentImageProvider == nil {
            MemoryImageDecoding.store(
                decoded, for: mediaAssetID, context: context,
                maxPixelSize: MailLetterPhotoCache.maxPixelSize, generation: generation
            )
        }
        withAnimation(PaeoniaMotion.stateChange) {
            load = ImageLoad(decoded, for: mediaAssetID)
        }
    }
}
