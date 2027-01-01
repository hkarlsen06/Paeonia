import SwiftUI

/// The two partners as the story screens show them.
struct StoryPeople: Equatable {
    var currentUserID: UUID?
    var currentName: String
    var currentPhotoAssetID: UUID?
    var partnerUserID: UUID?
    var partnerName: String
    var partnerPhotoAssetID: UUID?

    func isOwn(_ story: Story) -> Bool {
        story.authorUserID == currentUserID
    }

    func name(of story: Story) -> String {
        isOwn(story) ? currentName : partnerName
    }

    func photoAssetID(of story: Story) -> UUID? {
        isOwn(story) ? currentPhotoAssetID : partnerPhotoAssetID
    }

    func tint(of story: Story) -> Color {
        isOwn(story) ? .paeoniaMe : .paeoniaPartner
    }
}

/// A portrait on Home and on the note screen that flies out of it. With a story on Home it shows
/// that story's photo, or its video's first frame. The portrait stays until the picture is ready,
/// and when it can't be loaded. Showing the picture never marks the story as opened.
struct StoryFaceAvatar: View {
    let story: Story.DisplayMedia?
    let mediaAssetID: UUID?
    let name: String
    let tint: Color
    let size: CGFloat
    var decoration: AvatarDecoration = .none

    @Environment(\.attachmentImageProvider) private var attachmentImageProvider
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var load: ImageLoad<Story.DisplayMedia>
    @State private var retries = 0

    /// One size for every face, so the note screen finds the picture Home decoded.
    private static let maxPixelSize = 640

    private struct Request: Equatable {
        let story: Story.DisplayMedia?
        let retries: Int
    }

    init(
        story: Story.DisplayMedia?, mediaAssetID: UUID?, name: String, tint: Color, size: CGFloat,
        decoration: AvatarDecoration = .none
    ) {
        self.story = story
        self.mediaAssetID = mediaAssetID
        self.name = name
        self.tint = tint
        self.size = size
        self.decoration = decoration
        _load = State(initialValue: story.flatMap { story in
            Self.cached(story).map { .loaded(story, $0) }
        } ?? .loading)
    }

    private var picture: UIImage? {
        guard let story, Self.isSameAccount(story) else { return nil }
        return load.image(for: story)
    }

    var body: some View {
        PaeoniaDecoratedAvatar(
            mediaAssetID: mediaAssetID, name: name, tint: tint, size: size, decoration: decoration,
            picture: picture
        )
        .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: picture)
        .task(id: Request(story: story, retries: retries)) { await loadPicture() }
    }

    private func loadPicture() async {
        guard let story, load.image(for: story) == nil else { return }
        let image: UIImage? = if let cached = Self.cached(story) { cached } else { await decode(story) }
        guard !Task.isCancelled else { return }
        load = ImageLoad(image, for: story)
        guard image == nil else { return }
        // As for other pictures, one that failed is tried again once the phone is back online.
        for await _ in NetworkReconnectSignal.shared.reconnects() {
            guard !Task.isCancelled else { return }
            retries += 1
            return
        }
    }

    private static func context(of story: Story.DisplayMedia) -> MediaReadContext {
        story.reference.isVideo ? story.context.video : story.context
    }

    /// The account and keys are still the ones the story was read with. Unlike `isCurrent` this
    /// also holds in a developer scenario, which has no account.
    private static func isSameAccount(_ story: Story.DisplayMedia) -> Bool {
        context(of: story).cacheKey(for: story.reference.assetID)?.id == story.cacheID
    }

    private static func cached(_ story: Story.DisplayMedia) -> UIImage? {
        MemoryImageDecoding.cachedImage(
            for: story.reference.assetID, context: context(of: story), maxPixelSize: maxPixelSize
        )
    }

    private func decode(_ story: Story.DisplayMedia) async -> UIImage? {
        let id = story.reference.assetID
        let context = Self.context(of: story)
        let generation = MemoryImageDecoding.generation
        var image: UIImage?
        if story.reference.isVideo {
            image = await VideoPoster.image(
                forMediaAsset: id, context: context, maxPixelSize: CGFloat(Self.maxPixelSize)
            )
        } else if let provider = attachmentImageProvider ?? MemoryMediaImageService.shared,
                  let data = await provider.imageData(for: id, context: context) {
            image = await MemoryImageDecoding.downsample(data, maxPixelSize: Self.maxPixelSize)
        }
        guard let image, Self.isSameAccount(story), generation == MemoryImageDecoding.generation else { return nil }
        MemoryImageDecoding.store(
            image, for: id, context: context, maxPixelSize: Self.maxPixelSize, generation: generation
        )
        return image
    }
}

/// Decorated portraits use the separate story badge; plain portraits also show a ring.
struct StoryRingAvatar: View {
    let mediaAssetID: UUID?
    let name: String
    let tint: Color
    let ring: StoryRingState
    /// The newest story on Home, whose picture takes the portrait's place.
    var story: Story.DisplayMedia?
    var size: CGFloat = 60
    var decoration: AvatarDecoration = .none
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// The space between the photo and the ring.
    static let ringGap = PaeoniaSpacing.space4

    var body: some View {
        StoryFaceAvatar(
            story: story, mediaAssetID: mediaAssetID, name: name, tint: tint, size: size, decoration: decoration
        )
            .padding(Self.ringGap)
            .background {
                if decoration == .none {
                    ZStack {
                        Circle().fill(.paeoniaBackgroundPrimary)
                        ringShape
                    }
                }
            }
            .animation(reduceMotion ? nil : PaeoniaMotion.stateChange, value: ring)
            // Keeps the initials in the ring while both change size.
            .geometryGroup()
    }

    @ViewBuilder
    private var ringShape: some View {
        switch ring {
        case .unseen:
            Circle().strokeBorder(.paeoniaAccentPrimary, lineWidth: 3)
        case .seen:
            Circle().strokeBorder(.paeoniaTextTertiary, lineWidth: PaeoniaRadius.strokeDefault)
        case .noStory:
            EmptyView()
        }
    }
}
