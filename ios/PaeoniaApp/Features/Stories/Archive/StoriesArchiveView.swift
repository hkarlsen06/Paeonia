import SwiftUI

/// Every story the couple shared, newest first, so a story stays after it leaves Home.
/// Opened from the Stories row at the top of Memories.
struct StoriesArchiveView: View {
    let viewModel: StoriesViewModel
    let people: StoryPeople

    @State private var viewer: StoryViewerContent?
    @State private var shareable: PaeoniaShareable?
    @Environment(\.threadChatContext) private var chatContext
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled

    private static let tileHeight: CGFloat = 180
    private let columns = [GridItem(.adaptive(minimum: 104), spacing: PaeoniaSpacing.space8)]

    var body: some View {
        content
            .paeoniaTabBackdrop()
            .navigationTitle(Text(.storiesArchiveTitle))
            .navigationBarTitleDisplayMode(.inline)
            .paeoniaShareSheet(item: $shareable)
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
            PaeoniaEmptyStateView(
                title: .storiesArchiveEmptyTitle,
                message: .storiesArchiveEmptyMessage(people.partnerName),
                systemImage: "circle.dashed"
            )
            .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView {
                LazyVGrid(columns: columns, spacing: PaeoniaSpacing.space8) {
                    ForEach(Array(viewModel.stories.enumerated()), id: \.element.id) { position, story in
                        StoryArchiveTileButton { frame in
                            open(at: position, from: frame)
                        } label: {
                            tile(story)
                        }
                        .contextMenu {
                            shareButton(for: story)
                        }
                    }
                }
                .padding(.horizontal, PaeoniaSpacing.screenHorizontalPadding)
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
            shareable = StoryShare.shareable(for: story, people: people)
        } label: {
            Label {
                Text(canShare ? .commonShare : .shareSave)
            } icon: {
                Image(systemName: canShare ? "square.and.arrow.up" : "square.and.arrow.down")
            }
        }
    }

    private func tile(_ story: Story) -> some View {
        MemoryMediaImageView(
            media: story.media,
            height: Self.tileHeight,
            cornerRadius: PaeoniaRadius.radius12,
            allowsViewing: false
        )
        // A video's badge takes the bottom corner, so who and when move to the top.
        .overlay(alignment: story.isVideo ? .topLeading : .bottomLeading) {
            HStack(spacing: PaeoniaSpacing.space4) {
                PaeoniaProfilePhotoAvatar(
                    mediaAssetID: people.photoAssetID(of: story),
                    name: people.name(of: story),
                    tint: people.tint(of: story),
                    size: 20
                )
                Text(story.createdAt, format: .dateTime.day().month(.abbreviated))
                    .font(PaeoniaTypography.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.5), radius: 2)
            }
            .padding(PaeoniaSpacing.space8)
        }
        .overlay(alignment: .bottomTrailing) {
            StoredReactionBadge(target: .story(story.id))
                .padding(PaeoniaSpacing.space4)
        }
        .overlay(alignment: .topTrailing) { repliesMark(for: story) }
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
    /// "Video, 12 seconds" for a video, and whether the story has replies.
    fileprivate func tileValue(for story: Story) -> Text {
        let parts = [
            story.isVideo ? VideoBadge.accessibilityLabel(durationMs: story.durationMs) : nil,
            chatContext.summaries?.summary(for: .story(story.id)) != nil
                ? String(localized: .storiesArchiveTileReplies)
                : nil,
        ]
        return Text(verbatim: parts.compactMap(\.self).joined(separator: ", "))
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
            .padding(PaeoniaSpacing.space8)
            .background(.black.opacity(0.45), in: Circle())
            .overlay(alignment: .topTrailing) {
                if isUnread {
                    Circle()
                        .fill(.paeoniaAccentPrimary)
                        .frame(width: 10, height: 10)
                }
            }
            .padding(PaeoniaSpacing.space4)
            .accessibilityHidden(true)
    }
}

/// A tile that knows where it is on screen, so the story it opens can grow out of it.
private struct StoryArchiveTileButton<Label: View>: View {
    let action: (CGRect) -> Void
    @ViewBuilder let label: Label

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
            label.onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame.rect = $0 }
        }
        .buttonStyle(.plain)
    }
}

/// The way into the Stories archive, at the top of the Memories timeline.
struct MemoriesStoriesRow: View {
    let stories: [Story]
    let action: () -> Void

    private static let thumbnailSize: CGFloat = 40

    var body: some View {
        Button(action: action) {
            HStack(spacing: PaeoniaSpacing.space12) {
                thumbnails
                VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
                    Text(.storiesArchiveTitle)
                        .font(PaeoniaTypography.bodyEmphasis)
                        .foregroundStyle(.paeoniaTextPrimary)
                    Text(.storiesArchiveRowCount(stories.count))
                        .font(PaeoniaTypography.caption)
                        .foregroundStyle(.paeoniaTextSecondary)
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
                    media: story.media.withoutDuration,
                    height: Self.thumbnailSize,
                    cornerRadius: Self.thumbnailSize / 2,
                    allowsViewing: false
                )
                .frame(width: Self.thumbnailSize)
                .overlay(Circle().strokeBorder(.paeoniaBackgroundPrimary, lineWidth: 2))
            }
        }
        .accessibilityHidden(true)
    }
}
