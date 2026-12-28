import SwiftUI

/// One retry target in the middle of a failed photo or video. The story's tap zones
/// remain available around it to move on.
struct StoryMediaRetry: View {
    let message: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: PaeoniaSpacing.space8) {
                Image(systemName: "arrow.clockwise")
                    .font(.title2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(message)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(.white)
            .padding(PaeoniaSpacing.space16)
            .background(.black.opacity(0.62), in: .rect(cornerRadius: PaeoniaRadius.radius16))
            .contentShape(.rect)
        }
        .buttonStyle(.paeoniaPressableCard)
        .padding(.horizontal, PaeoniaSpacing.space24)
        .paeoniaReadableWidth()
    }
}

/// A round glass button on the story viewer.
struct StoryViewerIconButton: View {
    let systemImage: String
    let label: LocalizedStringResource
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 17, weight: .semibold))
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

/// Observable holder for the 20 Hz story progress tick so only `StoryProgressBars`
/// redraws on each tick instead of invalidating the full-screen `StoryViewer` tree.
@Observable
final class StoryViewerProgress {
    var value: Double = 0
}

/// The progress bars and the header, straight on the top of the story.
struct StoryViewerTopBar: View {
    let story: Story
    let people: StoryPeople
    let mode: StoryViewerContent.Mode
    let count: Int
    let index: Int
    let progress: StoryViewerProgress
    let playsOnItsOwn: Bool
    let onShare: () -> Void
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: PaeoniaSpacing.space8) {
            if mode == .home {
                StoryProgressBars(count: count, index: index, progress: progress, playsOnItsOwn: playsOnItsOwn)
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
    let progress: StoryViewerProgress
    let playsOnItsOwn: Bool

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
        return playsOnItsOwn ? progress.value : 1
    }
}

/// Who shared the story, when, and the close button.
struct StoryViewerHeader: View {
    let story: Story
    let people: StoryPeople
    let mode: StoryViewerContent.Mode
    let onShare: () -> Void
    let onClose: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.callBubbleSource) private var overlay

    var body: some View {
        HStack(spacing: PaeoniaSpacing.space8) {
            if let overlay, overlay.toolbarAvatarEdge != nil, !people.isOwn(story) {
                // The avatar is their picture already, and opens their card here as it does elsewhere.
                // Their plain picture holds the place until the avatar is in.
                let isAvatarIn = overlay.surroundings.avatarIsInPicture
                PresenceToolbarSlot(isPartnerPicture: true)
                    .background {
                        // The same request as the avatar's, so the photo is there at once.
                        ringed(PaeoniaProfilePhotoAvatar(
                            mediaAssetID: overlay.participants.partnerProfilePhotoAssetID,
                            name: people.name(of: story), tint: people.tint(of: story), size: Self.pictureSize,
                            handoff: overlay.avatarPhoto
                        ))
                        .opacity(isAvatarIn ? 0 : 1)
                    }
                    .animation(PaeoniaMotion.stateChange, value: isAvatarIn)
            } else {
                authorPicture
            }
            if !dynamicTypeSize.isAccessibilitySize {
                StoryViewerByline(story: story, people: people, mode: mode)
                    .givesWayToPresenceCard()
            }
            Spacer(minLength: 0)
            if overlay?.toolbarAvatarEdge == .trailing, people.isOwn(story) { PresenceToolbarSlot() }
            if story.media != nil { shareButton.givesWayToPresenceCard() }
            StoryViewerIconButton(systemImage: "xmark", label: .commonClose, action: onClose)
                .accessibilityIdentifier("story.viewer.close")
                .givesWayToPresenceCard()
        }
        // An iPad window's own buttons sit in this corner.
        .containerCornerOffset(.leading, sizeToFit: true)
    }

    private static let pictureSize: CGFloat = 36

    private var authorPicture: some View {
        ringed(PaeoniaProfilePhotoAvatar(
            mediaAssetID: people.photoAssetID(of: story), ownerID: story.authorUserID,
            name: people.name(of: story), tint: people.tint(of: story), size: Self.pictureSize
        ))
    }

    private func ringed(_ picture: PaeoniaProfilePhotoAvatar) -> some View {
        picture
            .overlay(Circle().strokeBorder(.white.opacity(0.9), lineWidth: 1.5))
            .accessibilityHidden(true)
            .givesWayToPresenceCard()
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
}

struct StoryViewerByline: View {
    let story: Story
    let people: StoryPeople
    let mode: StoryViewerContent.Mode

    var body: some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space2) {
            Text(people.name(of: story))
                .font(PaeoniaTypography.bodyEmphasis)
            subtitle
                .font(PaeoniaTypography.caption)
                .monospacedDigit()
                .foregroundStyle(.white.opacity(0.94))
        }
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(.white)
        .shadow(color: .paeoniaShadow.paeoniaShade(.medium), radius: 3, y: 1)
        .accessibilityElement(children: .combine)
    }

    /// On Home: when it was shared and how long it stays. In the archive: the date.
    @ViewBuilder
    private var subtitle: some View {
        switch mode {
        case .home:
            let age = age
            let left = timeLeft
            // Large text on a small phone breaks between the two, never inside one of them.
            ViewThatFits(in: .horizontal) {
                Text(.storiesViewerHomeSubtitle(age, left)).lineLimit(1)
                Text(.storiesViewerHomeSubtitleShort(age, left)).lineLimit(1)
                VStack(alignment: .leading, spacing: 0) {
                    Text(.storiesViewerHomePosted(age))
                    Text(.storiesViewerHomeTimeLeft(left))
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(.storiesViewerHomeSubtitle(age, left)))
        case .archive:
            Text(story.createdAt, format: .clock(date: .abbreviated))
        }
    }

    private var age: String {
        Duration.seconds(max(-story.createdAt.timeIntervalSinceNow, 1)).formatted(.units(
            allowed: [.hours, .minutes, .seconds], width: .abbreviated, maximumUnitCount: 1,
            fractionalPart: .hide(rounded: .down)
        ))
    }

    private var timeLeft: String {
        Duration.seconds(max(story.expiresAt.timeIntervalSinceNow, 60))
            .formatted(.units(allowed: [.hours, .minutes], width: .abbreviated, maximumUnitCount: 1))
    }
}

/// The gradient starts beyond the last line of the controls, even as they grow or wrap.
private struct StoryScrim: View {
    let edge: VerticalEdge
    private static let fadeLength: CGFloat = 80

    var body: some View {
        let shade = Color.black.opacity(0.62)
        shade
            .overlay(alignment: edge == .top ? .bottom : .top) {
                LinearGradient(
                    colors: [shade, .black.opacity(0)],
                    startPoint: edge == .top ? .top : .bottom,
                    endPoint: edge == .top ? .bottom : .top
                )
                .frame(height: Self.fadeLength)
                .offset(y: edge == .top ? Self.fadeLength : -Self.fadeLength)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// The photo can run under the sensor housing in landscape. Its controls stay inside the safe area.
struct StoryChromeLayout<Header: View, Reactions: View>: View {
    let insets: EdgeInsets
    @ViewBuilder let header: Header
    @ViewBuilder let reactions: Reactions

    var body: some View {
        VStack(spacing: 0) {
            VStack(spacing: PaeoniaSpacing.space12) { header }
                .padding(.top, insets.top)
                .storyScrim(edge: .top, insets: insets)
            Spacer(minLength: 0)
            VStack(spacing: 0) { reactions }
                .padding(.bottom, insets.bottom + PaeoniaSpacing.space12)
                .storyScrim(edge: .bottom, insets: insets)
        }
    }
}

private extension View {
    func storyScrim(edge: VerticalEdge, insets: EdgeInsets) -> some View {
        frame(maxWidth: .infinity)
            .padding(.leading, insets.leading + PaeoniaSpacing.space12)
            .padding(.trailing, insets.trailing + PaeoniaSpacing.space12)
            .background(StoryScrim(edge: edge))
    }
}

/// On your own story, whether the partner has opened it, with actions for that story.
struct StoryViewerOwnFooter<Actions: View>: View {
    let story: Story
    let partnerName: String
    let statusHeight: CGFloat
    @ViewBuilder let actions: Actions
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: PaeoniaSpacing.space8))
            : AnyLayout(HStackLayout(spacing: PaeoniaSpacing.space8))
        let status = self.status
        layout {
            PaeoniaFittingScroll(maxHeight: statusHeight) {
                Label {
                    Text(status.text)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: status.symbol)
                        .accessibilityHidden(true)
                }
                .font(dynamicTypeSize.isAccessibilitySize ? PaeoniaTypography.caption : PaeoniaTypography.body)
                .foregroundStyle(.white)
                .padding(.leading, PaeoniaSpacing.space4)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: PaeoniaSpacing.space8) { actions }
                .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, alignment: .trailing)
        }
    }

    private var status: (text: LocalizedStringResource, symbol: String) {
        if story.isSending { return (.dailyChatStatusSending, "arrow.up.circle") }
        if story.seenAt == nil { return (.storiesViewerNotSeen(partnerName), "eye.slash") }
        return (.storiesViewerSeen(partnerName), "eye")
    }
}

/// Black behind the story, with its photo blurred over it out to the screen's edges, so the
/// status bar and the room around the small story above its chat take the photo's colours.
struct StoryBackdrop: View {
    /// A photo that is on screen, so it is in the decoded cache.
    let story: Story?

    var body: some View {
        Color.black
            .overlay {
                if let media = story?.displayMedia, case let .photo(assetID) = media.reference,
                   let photo = MemoryImageDecoding.cachedImage(
                    for: assetID, context: media.context, maxPixelSize: StoryPhotoView.maxPixelSize
                   )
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
