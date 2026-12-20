import SwiftUI
import UIKit

/// Shared provider for revealed answer images, created once. Nil when the Convex
/// client can't be configured (previews/tests), in which case images show a quiet
/// placeholder instead of loading.
nonisolated enum DailyAnswerMediaImageProviderFactory {
    static let shared: (any DailyAnswerMediaImageProviding)? = DailyAnswerMediaImageService.shared
}

/// A small pill row for choosing which kind to answer with, shown only when a
/// question genuinely accepts more than one (e.g. photo or text).
struct DailyAnswerKindPicker: View {
    let kinds: [DailyChallengeAnswerKind]
    let selection: DailyChallengeAnswerKind?
    let onSelect: (DailyChallengeAnswerKind) -> Void

    @Environment(\.dailyAnswerComposerColors) private var colors

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            ForEach(kinds) { kind in
                pill(for: kind)
            }
        }
    }

    private func pill(for kind: DailyChallengeAnswerKind) -> some View {
        let isSelected = kind == selection
        return Button {
            PaeoniaHaptics.selection()
            onSelect(kind)
        } label: {
            Label {
                Text(kind.composerTitle)
            } icon: {
                Image(systemName: kind.composerIcon).accessibilityHidden(true)
            }
            .font(PaeoniaTypography.caption.weight(.semibold))
            .padding(.horizontal, PaeoniaSpacing.space12)
            .padding(.vertical, PaeoniaSpacing.space8)
            .foregroundStyle(isSelected ? colors.foreground : colors.secondary)
            // Unselected pills are darker than the question card they sit on.
            .background(isSelected ? colors.selected : colors.control)
            .clipShape(Capsule())
        }
        .buttonStyle(.plain)
        .animation(PaeoniaMotion.stateChange, value: isSelected)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Shown for a media answer that's saved on the device and finishing its upload in
/// the background, so the user knows it's handled even when they're offline. A photo
/// shows a thumbnail; a voice note stays playable straight from its staged bytes.
/// Shows whatever a still-sending answer carries — a photo or voice note, a partner
/// pick, and/or a text caption — so the user sees what they saved is safe (even
/// offline) while it finishes sending. A combined answer shows all of its parts.
struct DailySendingAnswerView: View {
    var mediaKind: DailyChallengeAnswerKind = .photo
    var mediaData: Data?
    var voiceDurationMs: Int?
    var partnerChoiceName: String?
    var text: String?
    var mediaAccessibilityText: String?
    @State private var imageViewerSelection: PaeoniaImageViewerSelection?

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
            mediaPreview
            if mediaData != nil {
                DailyMediaAccessibilityText(text: mediaAccessibilityText, isVoice: mediaKind == .voice)
            }

            if let partnerChoiceName {
                Text(partnerChoiceName)
                    .font(PaeoniaTypography.body.weight(.semibold))
                    .foregroundStyle(.paeoniaTextPrimary)
            }

            if let text, !text.isEmpty {
                Text(text)
                    .font(PaeoniaTypography.body)
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .paeoniaImageViewer(selection: $imageViewerSelection)
    }

    @ViewBuilder
    private var mediaPreview: some View {
        if mediaKind == .voice {
            if let mediaData {
                DailyVoicePlaybackView(source: .data(mediaData), fallbackDurationMs: voiceDurationMs)
            }
        } else if let mediaData {
            DailyDecodedPhoto(data: mediaData) { uiImage in
                // Sized by the rectangle, with the photo as a clipped overlay — so a
                // `scaledToFill` photo crops within these bounds rather than widening the
                // card (same reason as `DailyAnswerImageView`).
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
                    .fill(.paeoniaSurfaceSecondary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 220)
                    .overlay {
                        if let uiImage {
                            Image(uiImage: uiImage)
                                .resizable()
                                .scaledToFill()
                                .accessibilityHidden(true)
                        }
                    }
                    .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
                    .contentShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
                    .onTapGesture {
                        guard let uiImage else { return }
                        imageViewerSelection = PaeoniaImageViewerSelection(image: uiImage)
                    }
                    .allowsHitTesting(uiImage != nil)
                    .accessibilityHidden(uiImage == nil)
                    .accessibilityLabel(Text(.dailyChallengePhotoAnswerAccessibility))
                    .accessibilityAddTraits(.isButton)
            } failure: {
                EmptyView()
            }
        }
    }
}

/// Loads and shows a revealed photo answer. Fetches a signed download once, caches
/// it, and shows a quiet placeholder while loading. If the download fails, tapping
/// the placeholder tries again.
struct DailyAnswerImageView: View {
    static let defaultHeight: CGFloat = 220

    let mediaAssetID: UUID?
    let context: MediaReadContext
    var provider: (any DailyAnswerMediaImageProviding)? = DailyAnswerMediaImageProviderFactory.shared
    var height: CGFloat = defaultHeight
    var allowsViewing = true

    private let authoredDescription: String?

    @Environment(\.threadChatMenu) private var threadChatMenu
    @State private var load = ImageLoad<LoadKey>.loading
    /// Bumped by a tap on the failed placeholder to run the load again.
    @State private var attempt = 0
    @State private var imageViewerSelection: PaeoniaImageViewerSelection?

    init(
        mediaAssetID: UUID?,
        context: MediaReadContext,
        provider: (any DailyAnswerMediaImageProviding)? = DailyAnswerMediaImageProviderFactory.shared,
        height: CGFloat = defaultHeight,
        allowsViewing: Bool = true,
        authoredDescription: String? = nil
    ) {
        self.mediaAssetID = mediaAssetID
        self.context = context
        self.provider = provider
        self.height = height
        self.allowsViewing = allowsViewing
        self.authoredDescription = authoredDescription
        // A photo shown before is in the first frame, with no placeholder in between.
        let key = Self.cacheKey(for: mediaAssetID, context: context, height: height)
        if let cached = key.flatMap(PaeoniaImageMemoryCache.image(forKey:)) {
            let key = LoadKey(mediaAssetID: mediaAssetID, context: context, attempt: 0)
            _load = State(initialValue: .loaded(key, cached))
        }
    }

    /// The memory cache holds the copy decoded for this frame height, not the full photo.
    private static func cacheKey(for mediaAssetID: UUID?, context: MediaReadContext, height: CGFloat) -> String? {
        guard let mediaAssetID, let key = context.cacheKey(for: mediaAssetID) else { return nil }
        return "answer-\(key.name)-\(MemoryImageDecoding.maxPixelSize(forHeight: height))"
    }

    private struct LoadKey: Hashable {
        let mediaAssetID: UUID?
        let context: MediaReadContext
        let attempt: Int
    }

    private var loadKey: LoadKey { LoadKey(mediaAssetID: mediaAssetID, context: context, attempt: attempt) }
    private var image: UIImage? { load.image(for: loadKey) }
    private var didFail: Bool { load.hasFailed(for: loadKey) }

    var body: some View {
        // The surface rectangle owns the size (full available width × fixed height), so
        // the photo rides as a clipped overlay. A `scaledToFill` image used as the base
        // view reports its oversized fill dimensions to layout and widens the whole
        // card; as an overlay it fills and crops within these bounds instead.
        RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous)
            .fill(.paeoniaSurfaceSecondary)
            .frame(maxWidth: .infinity)
            .frame(height: height)
            .overlay { content }
            .clipShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
            // The revealed photo (or the failure glyph) fades in over the quiet
            // placeholder instead of snapping into the frame when the download lands.
            .animation(PaeoniaMotion.stateChange, value: image != nil)
            .animation(PaeoniaMotion.stateChange, value: didFail)
            .task(id: loadKey) { await loadPhoto() }
            .contentShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius12, style: .continuous))
            .onTapGesture {
                guard threadChatMenu?.isPresented != true else { return }
                if didFail {
                    attempt += 1
                } else {
                    presentImageViewer()
                }
            }
            .accessibilityLabel(Text(verbatim: accessibilityLabel))
            .accessibilityAddTraits((image != nil && allowsViewing) || didFail ? .isButton : [])
            .paeoniaImageViewer(selection: $imageViewerSelection)
    }

    private var accessibilityLabel: String {
        if didFail { return String(localized: .dailyChallengePhotoLoadFailed) }
        return authoredDescription?.trimmedNonEmpty ?? String(localized: .dailyChallengePhotoAnswerAccessibility)
    }

    @ViewBuilder
    private var content: some View {
        if let image {
            Image(uiImage: image)
                .resizable()
                .scaledToFill()
        } else if didFail {
            VStack(spacing: PaeoniaSpacing.space8) {
                Image(systemName: "arrow.clockwise")
                    .font(.title2)
                    .foregroundStyle(.paeoniaTextTertiary)
                Text(.dailyChallengePhotoLoadFailed)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.paeoniaTextSecondary)
                    .multilineTextAlignment(.center)
            }
            .padding(PaeoniaSpacing.space12)
            .accessibilityHidden(true)
        } else {
            ProgressView()
        }
    }

    private func loadPhoto() async {
        // Already showing this photo from memory. A new photo or a retry loads again.
        let loadKey = loadKey
        let key = Self.cacheKey(for: mediaAssetID, context: context, height: height)
        if let image, let key, image === PaeoniaImageMemoryCache.image(forKey: key) { return }
        load = .loading

        guard let mediaAssetID, let provider else {
            load = .failed(loadKey)
            return
        }

        let loaded = await Self.loadIntoMemory(mediaAssetID, context: context, provider: provider, height: height)
        guard !Task.isCancelled else { return }
        load = ImageLoad(loaded, for: loadKey)
    }

    /// Loads the photo into the memory cache, so a view made afterwards shows it in its
    /// first frame. The chat waits on this before it plays a photo answer's reveal.
    static func preload(
        _ mediaAssetID: UUID,
        context: MediaReadContext,
        provider: (any DailyAnswerMediaImageProviding)? = DailyAnswerMediaImageProviderFactory.shared,
        height: CGFloat = defaultHeight
    ) async {
        guard let provider,
              let key = cacheKey(for: mediaAssetID, context: context, height: height),
              PaeoniaImageMemoryCache.image(forKey: key) == nil
        else { return }
        _ = await loadIntoMemory(mediaAssetID, context: context, provider: provider, height: height)
    }

    private static func loadIntoMemory(
        _ mediaAssetID: UUID, context: MediaReadContext, provider: any DailyAnswerMediaImageProviding, height: CGFloat
    ) async -> UIImage? {
        let generation = PaeoniaImageMemoryCache.generation
        guard let data = await provider.imageData(for: mediaAssetID, context: context),
              !Task.isCancelled else { return nil }
        // Decoded off the main thread at the size this frame needs, so the memory cache
        // pays for that copy and not for the full camera photo.
        let loaded = await MemoryImageDecoding.downsample(
            data,
            maxPixelSize: MemoryImageDecoding.maxPixelSize(forHeight: height)
        )
        if let loaded, !Task.isCancelled, let key = cacheKey(for: mediaAssetID, context: context, height: height) {
            PaeoniaImageMemoryCache.store(loaded, forKey: key, generation: generation)
        }
        return loaded
    }

    /// Opens the viewer immediately with the shown preview and upgrades to a
    /// zoom-sized copy in the background.
    private func presentImageViewer() {
        guard allowsViewing, let image else { return }
        guard let mediaAssetID, let provider else {
            imageViewerSelection = PaeoniaImageViewerSelection(image: image)
            return
        }
        let item = PaeoniaImageViewerItem(
            id: mediaAssetID,
            image: image,
            accessibilityText: authoredDescription,
            saveDataLoader: { await provider.imageData(for: mediaAssetID, context: context) },
            imageLoader: {
                guard let data = await provider.imageData(for: mediaAssetID, context: context) else { return nil }
                return await MemoryImageDecoding.downsample(data, maxPixelSize: Self.viewerPixelSize)
            }
        )
        imageViewerSelection = PaeoniaImageViewerSelection(items: [item], initialItemID: item.id)
    }

    private static let viewerPixelSize = 2_048
}

nonisolated extension DailyQuestionAnswerDetail {
    var photoContext: MediaReadContext { .init(.daily, parentID: answerID, authorID: answerUserID) }
}
