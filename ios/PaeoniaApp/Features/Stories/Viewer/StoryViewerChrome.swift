import SwiftUI

/// A round glass button on the story viewer.
struct StoryViewerIconButton: View {
    let systemImage: String
    let label: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
        }
        .buttonStyle(PaeoniaGlassCircleButtonStyle(face: 40))
        .accessibilityLabel(Text(label))
    }
}

struct StoryNavigationControls: View {
    let canGoBack: Bool
    let automaticAdvanceAvailable: Bool
    @Binding var isPaused: Bool
    let onPrevious: () -> Void
    let onNext: () -> Void

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space12) {
            StoryViewerIconButton(systemImage: "chevron.left", label: .storiesViewerPrevious, action: onPrevious)
                .disabled(!canGoBack)
                .accessibilityIdentifier("story.viewer.previous")
            Spacer(minLength: 0)
            if automaticAdvanceAvailable {
                StoryViewerIconButton(
                    systemImage: isPaused ? "play.fill" : "pause.fill",
                    label: isPaused ? .storiesViewerResume : .storiesViewerPause
                ) { isPaused.toggle() }
                .accessibilityIdentifier("story.viewer.pause")
            }
            Spacer(minLength: 0)
            StoryViewerIconButton(systemImage: "chevron.right", label: .storiesViewerNext, action: onNext)
                .accessibilityIdentifier("story.viewer.next")
        }
    }
}

/// The progress bars and the header, straight on the top of the story.
struct StoryViewerTopBar: View {
    let story: Story
    let people: StoryPeople
    let mode: StoryViewerContent.Mode
    let count: Int
    let index: Int
    let progress: Double
    let onShare: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if mode == .home {
                StoryProgressBars(count: count, index: index, progress: progress)
                    .padding(.horizontal, PaeoniaSpacing.space4)
            }
            StoryViewerHeader(story: story, people: people, mode: mode, onShare: onShare, onClose: onClose)
        }
    }
}

/// One bar per story at the top of the viewer. Bars before the current one are full.
struct StoryProgressBars: View {
    let count: Int
    let index: Int
    /// How far through the current story, 0 to 1.
    let progress: Double

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space4) {
            ForEach(0..<count, id: \.self) { position in
                GeometryReader { proxy in
                    Capsule()
                        .fill(.white.opacity(0.35))
                        .overlay(alignment: .leading) {
                            Capsule()
                                .fill(.white)
                                .frame(width: proxy.size.width * fill(at: position))
                        }
                }
                .frame(height: 2.5)
            }
        }
        .shadow(color: .paeoniaShadow.paeoniaShade(.soft), radius: 2)
        .accessibilityHidden(true)
    }

    private func fill(at position: Int) -> Double {
        if position < index { return 1 }
        if position > index { return 0 }
        return progress
    }
}

/// Who shared the story, when, and the close button.
struct StoryViewerHeader: View {
    let story: Story
    let people: StoryPeople
    let mode: StoryViewerContent.Mode
    let onShare: () -> Void
    let onClose: () -> Void

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            PaeoniaProfilePhotoAvatar(
                mediaAssetID: people.photoAssetID(of: story),
                name: people.name(of: story),
                tint: people.tint(of: story),
                size: 36
            )
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 0) {
                Text(people.name(of: story))
                    .font(PaeoniaTypography.bodyEmphasis)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(PaeoniaTypography.caption)
                    .foregroundStyle(.white.opacity(0.85))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white)
            .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 3, y: 1)
            .accessibilityElement(children: .combine)
            Spacer(minLength: 0)
            shareButton
            StoryViewerIconButton(systemImage: "xmark", label: .commonClose, action: onClose)
                .accessibilityIdentifier("story.viewer.close")
        }
    }

    /// Your own story opens Share. A story from your partner opens Save to Photos, since
    /// only its author can send it on.
    private var shareButton: some View {
        let canShare = people.isOwn(story)
        return StoryViewerIconButton(
            systemImage: canShare ? "square.and.arrow.up" : "square.and.arrow.down",
            label: canShare ? .commonShare : .shareSave,
            action: onShare
        )
        .accessibilityIdentifier("story.share")
    }

    /// On Home: when it was shared and how long it stays. In the archive: the date.
    private var subtitle: String {
        switch mode {
        case .home:
            let posted = story.createdAt.formatted(.relative(presentation: .named))
            let left = Duration.seconds(max(story.expiresAt.timeIntervalSinceNow, 60))
                .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1))
            return String(localized: .storiesViewerHomeSubtitle(posted, left))
        case .archive:
            return story.createdAt.formatted(date: .abbreviated, time: .shortened)
        }
    }
}

/// Darkens the top or bottom of the story, so the white bars and text on it read on any photo.
struct StoryScrim: View {
    let edge: VerticalEdge

    var body: some View {
        LinearGradient(
            colors: [.black.opacity(0.55), .black.opacity(0)],
            startPoint: edge == .top ? .top : .bottom,
            endPoint: edge == .top ? .bottom : .top
        )
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// Black behind the story, with its photo blurred over it out to the screen's edges, so the
/// status bar and the room around the small story above its chat take the photo's colours.
struct StoryBackdrop: View {
    /// A photo that is on screen, so it is in the decoded cache.
    let photoID: UUID?

    var body: some View {
        Color.black
            .overlay {
                if let photoID,
                   let photo = MemoryImageDecoding.cachedImage(for: photoID, maxPixelSize: StoryPhotoView.maxPixelSize)
                {
                    Image(uiImage: photo)
                        .resizable()
                        .scaledToFill()
                        .blur(radius: 60)
                        .opacity(0.45)
                        .accessibilityHidden(true)
                }
            }
            .clipped()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
