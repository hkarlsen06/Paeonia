import SwiftUI

/// Every story the couple shared, newest first, so a story stays after it leaves Home.
/// Opened from the Stories row at the top of Memories.
struct StoriesArchiveView: View {
    let viewModel: StoriesViewModel
    let people: StoryPeople

    @State private var viewer: StoryViewerContent?
    @State private var shareable: PaeoniaShareable?
    @State private var sharedMedia: Story.DisplayMedia?
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(ReactionStore.self) private var reactionStore: ReactionStore?

    private static let tileHeight: CGFloat = 216
    private var columns: [GridItem] {
        // The top corners hold up to two reactions and the mark for replies.
        if dynamicTypeSize.isAccessibilitySize { return [GridItem(.flexible())] }
        return [GridItem(.adaptive(minimum: 148), spacing: PaeoniaSpacing.space12)]
    }

    var body: some View {
        content
            .paeoniaTabBackdrop()
            .navigationTitle(Text(.storiesArchiveTitle))
            .navigationBarTitleDisplayMode(.inline)
            .paeoniaShareSheet(item: $shareable)
            .onChange(of: viewModel.stories) { _, stories in
                if shareable != nil, let sharedMedia, !stories.contains(where: { $0.displayMedia == sharedMedia }) {
                    shareable = nil
                }
            }
            .fullScreenCover(item: $viewer) { content in
                StoryViewer(
                    content: content, people: people, viewModel: viewModel,
                    removeCover: { removeCover(content) }
                )
                .analyticsScreen("story_viewer")
                .presentationBackground(.clear)
            }
    }

    @ViewBuilder
    private var content: some View {
        if viewModel.stories.isEmpty {
            ScrollView {
                PaeoniaEmptyStateView(
                    title: .storiesArchiveEmptyTitle,
                    message: .storiesArchiveEmptyMessage(people.partnerName),
                    systemImage: "circle.dashed"
                )
                .contentMargins(for: .container, edges: .horizontal)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: columns, alignment: .leading, spacing: PaeoniaSpacing.space20) {
                    ForEach(Array(viewModel.stories.enumerated()), id: \.element.id) { position, story in
                        tile(story, at: position)
                    }
                }
                .contentMargins(for: .container, edges: .horizontal)
                .padding(.vertical, PaeoniaSpacing.space16)
                .paeoniaReadableWidth()
            }
        }
    }

    /// Opens the stories at `position`, grown out of its tile. They slide up instead under Reduce
    /// Motion and VoiceOver, and before the tile has been measured.
    private func open(at position: Int, from frame: CGRect) {
        var content = StoryViewerContent(stories: viewModel.stories, startIndex: position, mode: .archive)
        guard let source = StoryViewerSource(frame: frame, cornerRadius: PaeoniaRadius.radius12),
              !reduceMotion, !voiceOverEnabled else {
            viewer = content
            return
        }
        content.source = source
        withoutCoverSlide { viewer = content }
    }

    private func removeCover(_ content: StoryViewerContent) {
        guard viewer?.id == content.id else { return }
        withoutCoverSlide { viewer = nil }
    }

    /// Your own story can be shared. A story from your partner can only be saved.
    private func shareButton(for story: Story) -> some View {
        let canShare = people.isOwn(story)
        return Button {
            sharedMedia = story.displayMedia
            shareable = StoryShare.shareable(for: story, people: people)
        } label: {
            Label {
                Text(canShare ? .commonShare : .shareSave)
            } icon: {
                Image(systemName: canShare ? "square.and.arrow.up" : "square.and.arrow.down")
            }
        }
    }

    private func tile(_ story: Story, at position: Int) -> some View {
        StoryArchiveTileButton { frame in
            open(at: position, from: frame)
        } media: {
            MemoryMediaImageView(
                media: story.media, context: story.mediaContext,
                height: Self.tileHeight,
                cornerRadius: PaeoniaRadius.radius12,
                allowsViewing: false
            )
            .overlay(alignment: .topLeading) {
                StoredReactionBadge(target: .story(story.id), style: .photo)
                    .padding(PaeoniaSpacing.space8)
            }
            .overlay(alignment: .topTrailing) { repliesMark(for: story) }
        } caption: {
            HStack(spacing: PaeoniaSpacing.space8) {
                PaeoniaProfilePhotoAvatar(
                    mediaAssetID: people.photoAssetID(of: story), ownerID: story.authorUserID,
                    name: people.name(of: story),
                    tint: people.tint(of: story),
                    size: 24
                )
                Text(story.createdAt, format: .dateTime.day().month(.abbreviated))
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(.paeoniaTextPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, PaeoniaSpacing.space4)
        }
        .contextMenu { if story.media != nil { shareButton(for: story) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(
            Text(.storiesArchiveTileAccessibility(
                people.name(of: story),
                story.createdAt.formatted(date: .abbreviated, time: .omitted)
            ))
        )
        .accessibilityValue(tileValue(for: story))
        .accessibilityAddTraits(.isButton)
    }
}

extension StoriesArchiveView {
    /// The contents of the photo and any marks on it are spoken as a single button.
    fileprivate func tileValue(for story: Story) -> Text {
        var parts = [String]()
        if story.isVideo { parts.append(VideoBadge.accessibilityLabel(durationMs: story.durationMs)) }
        if let description = story.accessibilityText?.trimmedNonEmpty { parts.append(description) }
        if let summaries = chatContext.summaries, summaries.summary(for: .story(story.id)) != nil {
            let unread = summaries.isUnread(.story(story.id))
            parts.append(String(localized: unread ? .storiesViewerRepliesUnread : .storiesArchiveTileReplies))
        }
        if let reactionStore {
            let reactions = reactionStore.reactions(on: .story(story.id))
            if !reactions.isEmpty {
                parts.append(ReactionBadge.spokenDescription(of: reactions, participants: reactionStore.participants))
            }
        }
        return Text(verbatim: parts.joined(separator: ", "))
    }

    /// A story with replies says so, with a dot when the partner wrote one not read yet.
    @ViewBuilder
    fileprivate func repliesMark(for story: Story) -> some View {
        if chatContext.summaries?.summary(for: .story(story.id)) != nil {
            repliesBubble(isUnread: chatContext.summaries?.isUnread(.story(story.id)) ?? false)
        }
    }

    private func repliesBubble(isUnread: Bool) -> some View {
        Image(systemName: "bubble.left.fill")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.white)
            .frame(minWidth: 32, minHeight: 32)
            .background(.black.opacity(0.6), in: Circle())
            .overlay(alignment: .topTrailing) {
                if isUnread {
                    Circle()
                        .fill(.paeoniaAccentPrimary)
                        .frame(width: 10, height: 10)
                }
            }
            .padding(PaeoniaSpacing.space8)
            .accessibilityHidden(true)
    }
}

/// A tile that knows where it is on screen, so the story it opens can grow out of it.
private struct StoryArchiveTileButton<Media: View, Caption: View>: View {
    let action: (CGRect) -> Void
    @ViewBuilder let media: Media
    @ViewBuilder let caption: Caption

    /// Not observed, since only a tap reads it. A `@State` rect would redraw every tile on every
    /// scroll frame.
    @State private var frame = TileFrame()

    private final class TileFrame {
        var rect = CGRect.zero
    }

    var body: some View {
        Button {
            action(frame.rect)
        } label: {
            VStack(alignment: .leading, spacing: PaeoniaSpacing.space8) {
                media.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame.rect = $0 }
                caption
            }
            .contentShape(.rect)
        }
        .buttonStyle(.paeoniaPressableCard)
    }
}

/// The way into the Stories archive, at the top of the Memories timeline.
struct MemoriesStoriesRow: View {
    let stories: [Story]
    let action: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private static let thumbnailSize: CGFloat = 40

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space12))
        Button(action: action) {
            HStack(spacing: PaeoniaSpacing.space12) {
                layout {
                    thumbnails
                    VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                        Text(.storiesArchiveTitle)
                            .font(PaeoniaTypography.bodyEmphasis)
                            .foregroundStyle(.paeoniaTextPrimary)
                        Text(.storiesArchiveRowCount(stories.count))
                            .font(PaeoniaTypography.caption)
                            .foregroundStyle(.paeoniaTextSecondary)
                            .paeoniaRollingNumber(Double(stories.count))
                    }
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.paeoniaTextTertiary)
                    .accessibilityHidden(true)
            }
            .padding(PaeoniaSpacing.space12)
            .background(
                RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous)
                    .fill(.paeoniaSurfacePrimary)
            )
            .contentShape(RoundedRectangle(cornerRadius: PaeoniaRadius.radius16, style: .continuous))
        }
        .buttonStyle(.paeoniaPressableCard)
        .accessibilityElement(children: .combine)
    }

    /// The newest three, overlapping.
    private var thumbnails: some View {
        HStack(spacing: -Self.thumbnailSize / 2) {
            ForEach(stories.prefix(3)) { story in
                // Without a length, a video's badge is only the play glyph, which fits here.
                MemoryMediaImageView(
                    media: story.media?.withoutDuration, context: story.mediaContext,
                    height: Self.thumbnailSize,
                    cornerRadius: Self.thumbnailSize / 2,
                    allowsViewing: false
                )
                .frame(width: Self.thumbnailSize)
                .overlay(Circle().strokeBorder(.paeoniaBackgroundPrimary, lineWidth: 2))
            }
        }
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .accessibilityHidden(true)
    }
}
