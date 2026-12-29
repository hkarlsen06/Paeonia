import SwiftUI

/// Full-screen stories. A tap on the right goes forward, a tap on the left goes back,
/// a swipe up opens the story's chat, a swipe down closes and a pinch zooms. Opening the
/// partner's story marks it seen. On your own story you can see whether your partner opened it, add
/// another, or delete it.
struct StoryViewer: View {
    let content: StoryViewerContent
    let people: StoryPeople
    let viewModel: StoriesViewModel
    /// Shown on your own stories from Home, where the viewer closes once it has run. Nil hides
    /// the Add button.
    var onAddStory: (() -> Void)?
    /// Removes a cover that has a `content.source`, once the story has shrunk back into it.
    var removeCover: (() -> Void)?

    @State private var stories: [Story]
    @State private var index: Int
    /// 0 to 1 through the current story on Home. A video's follows its playback and starts over
    /// each time the video does. Held in an `@Observable` box so 20 Hz ticks only redraw the bar.
    @State private var progress = StoryViewerProgress()
    @State private var isAutoAdvancePaused = false
    /// The story whose photo or first video frame showed. The timer waits for it.
    @State private var shownPhotoID: UUID?
    @State private var videoPlayback = StoryVideoPlayback()
    @State var zoom = StoryZoom()
    @State var dragOffset: CGFloat = 0
    /// Dragged from its place, until it is back.
    @State var isMoved = false
    /// The story fills the screen. False while it sits on `content.source`, before it grows
    /// and as it closes.
    @State var isOpen: Bool
    @State var isClosing = false
    /// True until the story has finished growing out of its source, so it starts playing at full size.
    @State var isGrowing: Bool
    /// The card fades over the end of its close, so the avatar or tile under it shows through.
    @State var isLanding = false
    /// The screen size when the story grew. A story whose window changed size since then
    /// closes with the cover's slide, because its source has moved.
    @State var openedScreen: CGSize?
    /// Resets to false when the touch ends or the system cancels it, so a cancelled
    /// drag still unpauses the story and springs back.
    @GestureState var isTouching = false
    /// When the finger came down on the story, while it is down.
    @State var touchStart: Date?
    @State var isHolding = false
    @State private var isConfirmingDelete = false
    @State private var isDeleting = false
    @State private var isReadingDescription = false
    @State private var shareable: PaeoniaShareable?
    /// The height of the reply field or your own story's buttons under the story.
    @State private var bottomBarHeight: CGFloat = 0
    /// The replies to the story on screen, and whether their chat is open over the story.
    @State var replies: StoryReplies
    @State var isShowingReplies = false
    /// The chat was opened from the reply field, so its composer takes focus once it is on screen.
    @State var focusesComposerOnOpen = false
    /// A push about a reply opens the replies once, not each time the person comes back to the story.
    @State var didOpenRequestedReplies = false
    /// The chat came up with the story, as from its row in Chats, so closing it leaves the story too.
    @State var repliesOpenedWithStory = false
    /// The chat in the panel under the small story. It stays from before the panel rises
    /// until the panel is down again, so the chat is there for both slides.
    @State var panelChat: ThreadChatViewModel?
    @State var isPanelRaised = false
    /// How small the card is above the panel, worked out as the panel rises.
    @State var storyShrink = StoryShrink()
    /// The whole screen, and the part of it inside the safe area without a keyboard, in global
    /// coordinates.
    @State var screen = CGSize.zero
    @State var safeFrame = CGRect.zero
    /// The latest safe area, keyboard or not. It becomes `safeFrame` once nothing keeps the old
    /// one (`keepsSafeFrame`), or at once when the window changes size, which a keyboard never does.
    @State private var measuredFrame = CGRect.zero
    @Environment(\.threadChatContext) var chatContext
    @Environment(\.callBubbleSource) var callOverlay
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityEnabled) private var assistiveTechnologyEnabled
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) var voiceOverEnabled
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityPresentation(.controls) private var showsControls
    @Environment(PaeoniaBannerCenter.self) var bannerCenter

    private static let storyDuration: Double = 6
    private static let tick: Double = 0.05
    private static let cardSpace = "StoryViewer.card"

    init(
        content: StoryViewerContent,
        people: StoryPeople,
        viewModel: StoriesViewModel,
        onAddStory: (() -> Void)? = nil,
        removeCover: (() -> Void)? = nil
    ) {
        self.content = content
        self.people = people
        self.viewModel = viewModel
        _replies = State(initialValue: viewModel.replies)
        self.onAddStory = onAddStory
        self.removeCover = removeCover
        _isOpen = State(initialValue: content.source == nil)
        _isGrowing = State(initialValue: content.source != nil)
        _stories = State(initialValue: content.stories)
        _index = State(initialValue: min(max(content.startIndex, 0), max(content.stories.count - 1, 0)))
    }

    var story: Story? {
        stories.indices.contains(index) ? stories[index] : nil
    }

    /// Upload completion keeps the story ID. Only its conversation needs to start again.
    private var replyTarget: StoryReplies.Target? {
        guard let story, !story.isSending, chatContext.isAvailable else { return nil }
        return StoryReplies.Target(id: story.id, media: story.displayMedia)
    }

    /// The current story's photo or video is on screen. A video that failed, or is
    /// loading again, is not, so its timer stops and the retry button owns the screen.
    private var isMediaShown: Bool {
        guard let story, story.media != nil, shownPhotoID == story.id else { return false }
        return !story.isVideo || videoPlayback.isReady(story)
    }

    /// A finger is on the story, it is zoomed, the delete question, the share screen or the partner's
    /// card is open, or the delete is on its way, or the story is growing or closing. A video pauses too.
    private var isPaused: Bool {
        touchStart != nil || zoom.isZoomed || isConfirmingDelete || isDeleting || shareable != nil || isShowingReplies
            || isReadingDescription || isGrowing || isClosing || callOverlay?.presence.mode.isExpanded == true
    }

    /// The photo on screen, once it shows. Nil for a video.
    private var shownPhoto: Story? {
        guard let story, case .photo = story.media, shownPhotoID == story.id else { return nil }
        return story
    }

    /// The app is in front and the App Lock doesn't cover it. Otherwise the stories wait: nothing plays,
    /// moves on or counts as seen.
    private var isAppOpen: Bool {
        scenePhase == .active && !AppLockModel.shared.isCovering
    }

    /// Reading and scanning must not race a timer. The same controls remain available
    /// when automatic advance is off, including when a system preference changes here.
    /// A video still plays then, and loops like it does on its own.
    private var playsOnItsOwn: Bool {
        content.mode == .home && !assistiveTechnologyEnabled && !reduceMotion && !isAutoAdvancePaused
    }

    var body: some View {
        ZStack {
            StoryBackdrop(story: shownPhoto)
                .opacity(isOpen ? backdropOpacity : 0)
                .ignoresSafeArea()
            if let story {
                page(for: story)
                    .environment(\.partnerOverlayMarksHold, isMoved || isClosing)
                    .scaleEffect(dragScale, anchor: .top)
                    .offset(y: dragOffset)
                    .allowsHitTesting(panelChat == nil && isOpen && !isClosing)
                    .accessibilityHidden(panelChat != nil)
            }
            repliesPanel
        }
        .accessibilityElement(children: .contain)
        .accessibilityAddTraits(.isModal)
        .accessibilityAction(.escape) {
            if isShowingReplies { closeReplies() } else { close() }
        }
        .overlay {
            Color.clear
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    measuredFrame = frame
                    if !keepsSafeFrame { safeFrame = frame }
                }
                .allowsHitTesting(false)
        }
        .background {
            Color.clear
                .onGeometryChange(for: CGSize.self) { $0.size } action: { screen = $0 }
                .ignoresSafeArea()
        }
        .onChange(of: keepsSafeFrame) { _, keeps in
            if !keeps { safeFrame = measuredFrame }
        }
        .onChange(of: screen) {
            safeFrame = measuredFrame
            if isPanelRaised { storyShrink = panelShrink }
            growFromSource()
        }
        .onChange(of: reduceMotion) { _, reduced in
            if reduced { settleFlight() }
        }
        // The keyboard opens inside the chat panel. It would otherwise lift the panel.
        .ignoresSafeArea(.keyboard, edges: panelChat == nil ? [] : .bottom)
        .onChange(of: isShowingReplies && isPanel) { _, showsPanel in
            if showsPanel {
                raisePanel()
            } else {
                lowerPanel()
            }
        }
        .task(id: touchStart) { await trackHold() }
        .onChange(of: isTouching) { _, touching in
            guard !touching, touchStart != nil else { return }
            touchStart = nil
            setHolding(false)
            if dragOffset != 0 { moveBack() }
        }
        .preferredColorScheme(.dark)
        .task(id: TimerKey(
            storyID: story?.id, mediaShown: isMediaShown,
            isPaused: isPaused, playsOnItsOwn: playsOnItsOwn, isAppOpen: isAppOpen
        )) {
            await runTimer()
        }
        .task(id: isMediaShown ? nextStory?.displayMedia : nil, priority: .low) {
            if isMediaShown, let next = nextStory?.displayMedia { await next.warm() }
        }
        .onChange(of: story?.displayMedia, initial: true) { _, _ in
            progress.value = 0
            shareable = nil
            if let story, story.isVideo {
                videoPlayback.load(story)
            } else {
                videoPlayback.stop()
            }
        }
        .onChange(of: isAppOpen ? story?.displayMedia : nil, initial: true) {
            if isAppOpen, let story, story.media != nil { viewModel.markSeen(story) }
        }
        .task(id: replyTarget) {
            if let story { await loadReplies(for: story) }
        }
        .onChange(of: viewModel.stories) { _, latest in
            // Metadata correction keeps the same story and timer position.
            stories = stories.map { shown in
                guard let updated = latest.first(where: { $0.id == shown.id }) else { return shown }
                if updated.displayMedia != shown.displayMedia || updated.unreadable != shown.unreadable {
                    return updated
                }
                var copy = shown
                copy.accessibilityText = updated.accessibilityText
                copy.isSending = updated.isSending
                return copy
            }
        }
        // A wide window and a landscape phone have no room above a panel, so the chat is a sheet.
        .sheet(isPresented: isPanel ? .constant(false) : $isShowingReplies) { repliesSheet }
        .alert(Text(.storiesViewerDeleteTitle), isPresented: $isConfirmingDelete) {
            Button(role: .cancel) {} label: { Text(.commonCancel) }
            Button(role: .destructive) {
                Task { await deleteCurrent() }
            } label: {
                Text(.storiesViewerDeleteAction)
            }
        } message: {
            Text(.storiesViewerDeleteMessage)
        }
        // The screen may be measured before or after this, so both start the growth.
        .onAppear { growFromSource() }
        .onDisappear { videoPlayback.stop() }
        .paeoniaShareSheet(item: $shareable)
        // The cover hides the app's banner, so show it here too.
        .paeoniaBanner(bannerCenter)
    }
}

// MARK: - Layout

extension StoryViewer {
    /// The story fills the screen, under the status bar and the reply field. Its size comes
    /// from the whole screen and the safe area without a keyboard, so the chat's keyboard
    /// doesn't move it. The reply field fades out while the chat is open.
    private func page(for story: Story) -> some View {
        ZStack {
            card(for: story)
                .frame(width: cardFrame.width, height: cardFrame.height)
                // The partner's avatar goes to its place on the story while the story grows.
                .environment(\.partnerOverlayRestSpace, isGrowing ? Self.cardSpace : nil)
                .coordinateSpace(.named(Self.cardSpace))
                .modifier(isPanelRaised ? storyShrink : StoryShrink())
                .modifier(StoryFlight(source: content.source, screen: screen, isOpen: isOpen, isLanding: isLanding))
                .position(x: cardFrame.midX, y: cardFrame.midY)
                .ignoresSafeArea()
            // Kept while the chat is open, so it fades back with the chat's slide instead of
            // appearing, and measured once, after which the bars over the story stay put.
            bottomBar(for: story)
                .padding(.horizontal, PaeoniaSpacing.space12)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { bottomBarHeight = $0 }
                .opacity(chromeOpacity)
                .paeoniaBannerBottomEdge(isActive: panelChat == nil)
                .padding(.bottom, PaeoniaSpacing.space8)
                .frame(maxHeight: .infinity, alignment: .bottom)
        }
    }

    /// The safe area may change in ways the card must not follow. A keyboard comes up while
    /// someone writes in the chat. The cover's slide away moves the viewer off
    /// screen at once, which would push the bars and their shade off the card.
    private var keepsSafeFrame: Bool {
        panelChat != nil || isClosing
    }

    /// Where the story is on screen: all of it. The chat shrinks it into a card.
    var cardFrame: CGRect {
        CGRect(origin: .zero, size: screen)
    }

    /// The story's bars stay clear of the status bar at the top and of the reply field and
    /// the home indicator at the bottom. They sit right on the safe area's top edge: below a
    /// Dynamic Island that edge already leaves about the gap between the bars and the header.
    private var chromeInsets: EdgeInsets {
        let safe = safeFrame.isEmpty ? cardFrame : safeFrame
        return EdgeInsets(
            top: safe.minY, leading: max(0, safe.minX),
            bottom: max(0, screen.height - safe.maxY) + bottomBarHeight + 2 * PaeoniaSpacing.space8,
            trailing: max(0, screen.width - safe.maxX)
        )
    }

    private func card(for story: Story) -> some View {
        ZStack {
            // Under the photo, so they take the touches while it loads and around its retry button.
            tapZones(for: story)
            Group {
                if let media = story.displayMedia {
                    if media.reference.isVideo {
                        StoryVideoView(playback: videoPlayback, story: story, zoom: zoom) {
                            shownPhotoID = story.id
                        }
                    } else {
                        StoryPhotoView(media: media, zoom: zoom) { shownPhotoID = story.id }
                    }
                } else {
                    Text(.storiesViewerPhotoFailed)
                        .foregroundStyle(.white)
                        .allowsHitTesting(false)
                }
            }
            .id(story.displayMedia)
            // The picture takes the touches that zoom it, so the story's gesture follows them there too.
            // A failed photo can be retried without moving on.
            .simultaneousGesture(touchGesture, including: isMediaShown ? .all : .subviews)
            // Beside the picture, not in it, so a tap on it doesn't move on to the next story too.
            VideoPlayOnButton(standstill: videoPlayback.standstill) { videoPlayback.setPlaying(true) }
            overlay(for: story)
                .opacity(chromeOpacity)
        }
        .background(.white.opacity(0.06))
        .clipShape(.rect(cornerRadius: PaeoniaRadius.radius24, style: .continuous))
    }

    /// The bars and text fade while a finger holds the story or it is zoomed, and as its chat
    /// slides up and back down.
    private var chromeOpacity: Double {
        ((isHolding || zoom.isZoomed) && !showsControls) || isPanelRaised || !isOpen ? 0 : 1
    }

    @ViewBuilder
    private func bottomBar(for story: Story) -> some View {
        if people.isOwn(story) {
            ownFooter(for: story)
        } else if chatContext.isAvailable {
            replyBar(for: story)
        }
    }

    /// The bars and header at the top of the card, and the reactions at its bottom, each over
    /// a shade that keeps the white on it readable on any photo.
    private func overlay(for story: Story) -> some View {
        StoryChromeLayout(insets: chromeInsets) {
            StoryViewerTopBar(
                story: story, people: people, mode: content.mode,
                count: stories.count, index: index, progress: progress, playsOnItsOwn: playsOnItsOwn,
                onShare: { shareable = StoryShare.shareable(for: story, people: people) },
                onClose: { close() }
            )
            .partnerOverlayRegion(.avoid)
            if showsControls { navigationControls }
            PaeoniaFittingScroll(maxHeight: metadataHeight) {
                VStack(spacing: PaeoniaSpacing.space8) {
                    if dynamicTypeSize.isAccessibilitySize {
                        StoryViewerByline(story: story, people: people, mode: content.mode)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    MediaAlternativeReadout(
                        text: story.accessibilityText, isVoice: false,
                        // A story still sending is not on the server, so its description can't change yet.
                        editingTarget: people.isOwn(story) && !story.isSending ? .story(storyID: story.id) : nil,
                        isCompact: true, onPresentationChanged: { isReadingDescription = $0 }
                    )
                    .padding(.horizontal, PaeoniaSpacing.space12)
                    .background(.black.opacity(0.6), in: Capsule())
                }
            }
        } reactions: {
            StoryReactionBar(story: story, people: people)
        }
    }

    /// Leave room for the close and navigation buttons, the reactions and the story itself.
    private var metadataHeight: CGFloat {
        max(PaeoniaSpacing.compactButtonHeight, safeFrame.height * (dynamicTypeSize.isAccessibilitySize ? 0.4 : 1 / 3))
    }

    private var navigationControls: some View {
        StoryNavigationControls(
            canGoBack: index > 0,
            automaticAdvanceAvailable: content.mode == .home && !assistiveTechnologyEnabled && !reduceMotion,
            isPaused: $isAutoAdvancePaused,
            onPrevious: goBack, onNext: goForward
        )
    }

    private func ownFooter(for story: Story) -> some View {
        StoryViewerOwnFooter(story: story, partnerName: people.partnerName, statusHeight: safeFrame.height / 4) {
            if chatContext.isAvailable { repliesButton(for: story) }
            if let onAddStory, content.mode == .home {
                StoryViewerIconButton(systemImage: "plus", label: .storiesHomeAddAccessibility) {
                    onAddStory()
                    close()
                }
            }
            StoryViewerIconButton(systemImage: "trash", label: .storiesViewerDeleteAction) {
                isConfirmingDelete = true
            }
            .disabled(isDeleting)
        }
    }

    // MARK: - Actions

    private struct TimerKey: Equatable {
        let storyID: UUID?
        let mediaShown: Bool
        let isPaused: Bool
        let playsOnItsOwn: Bool
        let isAppOpen: Bool
    }

    /// Fills the current bar while the photo shows, then moves on. Starts again from
    /// where it was after the delete question closes. A video plays while nothing pauses
    /// the story, and its bar follows the video's time. It loops, so only a tap moves on from it.
    private func runTimer() async {
        guard let story, isMediaShown else { return }
        if story.isVideo {
            await runVideo()
            return
        }
        guard playsOnItsOwn, !isPaused, isAppOpen else { return }
        while progress.value < 1 {
            try? await Task.sleep(for: .seconds(Self.tick))
            guard !Task.isCancelled, self.story?.id == story.id, !isPaused else { return }
            progress.value = min(progress.value + Self.tick / Self.storyDuration, 1)
        }
        goForward()
    }

    private func runVideo() async {
        let plays = !isPaused && isAppOpen
        videoPlayback.setPlaying(plays)
        guard plays, playsOnItsOwn else { return }
        while !Task.isCancelled {
            progress.value = videoPlayback.progress
            try? await Task.sleep(for: .seconds(Self.tick))
        }
    }

    func goForward() {
        if index + 1 < stories.count {
            index += 1
        } else {
            close()
        }
    }

    func goBack() {
        if index > 0 {
            index -= 1
        } else {
            progress.value = 0
            if story?.isVideo == true { videoPlayback.restart() }
        }
    }

    private func deleteCurrent() async {
        guard let story, !isDeleting else { return }
        isDeleting = true
        defer { isDeleting = false }
        guard await viewModel.delete(story) else { return }
        // A tap may have moved on while the delete was sent. Keep showing that story.
        let shownID = self.story?.id
        stories.removeAll { $0.id == story.id }
        if stories.isEmpty {
            // The story is gone, so nothing is left to shrink into its source.
            dismiss()
        } else if let shownID, shownID != story.id, let shown = stories.firstIndex(where: { $0.id == shownID }) {
            index = shown
        } else {
            index = min(index, stories.count - 1)
        }
    }
}

// MARK: - The next story

private extension StoryViewer {
    var nextStory: Story? {
        stories.indices.contains(index + 1) ? stories[index + 1] : nil
    }
}
