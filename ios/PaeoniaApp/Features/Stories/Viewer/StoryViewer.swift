import SwiftUI

/// What a story viewer shows: one person's stories from Home, or the archive in Memories.
struct StoryViewerContent: Identifiable {
    enum Mode {
        /// Stories still on Home. They play on their own and say how long they have left.
        case home
        /// Every story, from Memories. They move only on a tap and show their date.
        case archive
    }

    let id = UUID()
    let stories: [Story]
    let startIndex: Int
    let mode: Mode
    /// Opens the replies to the first story at once, for a push about a reply.
    var showsReplies = false
}

/// Full-screen stories. A tap on the right goes forward, a tap on the left goes back,
/// and a swipe down closes. Opening the partner's story marks it seen. On your own
/// story you can see whether your partner opened it, add another, or delete it.
struct StoryViewer: View {
    let content: StoryViewerContent
    let people: StoryPeople
    let viewModel: StoriesViewModel
    /// Shown on your own stories from Home. Nil hides the Add button.
    var onAddStory: (() -> Void)?

    @State private var stories: [Story]
    @State private var index: Int
    /// 0 to 1 through the current story on Home. A video's follows its playback.
    @State private var progress: Double = 0
    @State private var isAutoAdvancePaused = false
    /// The story whose photo or first video frame showed. The timer waits for it.
    @State private var shownPhotoID: UUID?
    @State private var videoPlayback = StoryVideoPlayback()
    @State private var dragOffset: CGFloat = 0
    /// Resets to false when the touch ends or the system cancels it, so a cancelled
    /// drag still unpauses the story and springs back.
    @GestureState private var isTouching = false
    /// When the finger came down on the story, while it is down.
    @State private var touchStart: Date?
    @State private var isHolding = false
    @State private var isConfirmingDelete = false
    @State private var isDeleting = false
    @State private var isReadingDescription = false
    @State private var shareable: PaeoniaShareable?
    /// The replies to the story on screen, and whether their chat is open over the story.
    @State var replies: StoryReplies
    @State var isShowingReplies = false
    /// A push about a reply opens the replies once, not each time the person comes back to the story.
    @State var didOpenRequestedReplies = false
    @FocusState var isReplyFocused: Bool
    @Environment(\.threadChatContext) var chatContext
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityEnabled) private var assistiveTechnologyEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityPresentation(.controls) private var showsControls
    @Environment(PaeoniaBannerCenter.self) var bannerCenter

    private static let storyDuration: Double = 6
    private static let tick: Double = 0.05

    init(
        content: StoryViewerContent,
        people: StoryPeople,
        viewModel: StoriesViewModel,
        onAddStory: (() -> Void)? = nil
    ) {
        self.content = content
        self.people = people
        self.viewModel = viewModel
        _replies = State(initialValue: viewModel.replies)
        self.onAddStory = onAddStory
        _stories = State(initialValue: content.stories)
        _index = State(initialValue: min(max(content.startIndex, 0), max(content.stories.count - 1, 0)))
    }

    private var story: Story? {
        stories.indices.contains(index) ? stories[index] : nil
    }

    /// The current story's photo or video is on screen. A video that failed, or is
    /// loading again, is not, so its timer stops and the retry button owns the screen.
    private var isMediaShown: Bool {
        guard let story, shownPhotoID == story.id else { return false }
        return !story.isVideo || videoPlayback.isReady(story.mediaAssetID)
    }

    /// A finger is on the story, the delete question or the share screen is open, or the
    /// delete is on its way. A video pauses too.
    private var isPaused: Bool {
        touchStart != nil || isConfirmingDelete || isDeleting || shareable != nil || isReplyFocused || isShowingReplies
            || isReadingDescription || replies.hasUnsentReply
    }

    /// A touch held at least this long is a hold, not a tap, so letting go doesn't move on.
    private static let holdDuration: TimeInterval = 0.25
    /// A touch that moved less than this is still a tap or a hold, not a drag.
    private static let touchSlop: CGFloat = 10
    /// Dragging the story down this far closes it.
    private static let closeDistance: CGFloat = 120
    private static let backdropFadeDistance: CGFloat = 360

    private var backdropOpacity: Double {
        max(0, 1 - Double(dragOffset / Self.backdropFadeDistance))
    }

    /// Reading and scanning must not race a timer. The same controls remain available
    /// when automatic advance is off, including when a system preference changes here.
    /// A video still plays then, and stays on its last frame at the end.
    private var playsOnItsOwn: Bool {
        content.mode == .home && !assistiveTechnologyEnabled && !reduceMotion && !isAutoAdvancePaused
    }

    var body: some View {
        ZStack {
            Color.black
                .opacity(backdropOpacity)
                .ignoresSafeArea()
            if let story {
                ZStack {
                    // The tap zones sit under the photo, which only takes taps on its retry
                    // button, so a failed photo can be retried without moving on.
                    tapZones(for: story)
                    Group {
                        if story.isVideo {
                            StoryVideoView(playback: videoPlayback, mediaAssetID: story.mediaAssetID) {
                                shownPhotoID = story.id
                            }
                        } else {
                            StoryPhotoView(mediaAssetID: story.mediaAssetID) { shownPhotoID = story.id }
                        }
                    }
                    .id(story.id)
                    .ignoresSafeArea(edges: .bottom)
                    overlay(for: story)
                        .opacity(isHolding && !showsControls ? 0 : 1)
                }
                .offset(y: dragOffset)
            }
        }
        .task(id: touchStart) { await trackHold() }
        .onChange(of: isTouching) { _, touching in
            guard !touching, touchStart != nil else { return }
            touchStart = nil
            setHolding(false)
            if dragOffset != 0 {
                withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
            }
        }
        .preferredColorScheme(.dark)
        .task(id: TimerKey(
            storyID: story?.id, mediaShown: isMediaShown,
            isPaused: isPaused, playsOnItsOwn: playsOnItsOwn, isAppActive: scenePhase == .active
        )) {
            await runTimer()
        }
        .task(id: isMediaShown ? nextStory?.id : nil, priority: .low) {
            if isMediaShown, let next = nextStory { await Self.warm(next) }
        }
        .onChange(of: story?.id, initial: true) { _, _ in
            progress = 0
            if let story, story.isVideo {
                videoPlayback.load(story.mediaAssetID)
            } else {
                videoPlayback.stop()
            }
            if let story {
                viewModel.markSeen(story)
                Task { await loadReplies(for: story) }
            }
        }
        .onChange(of: viewModel.stories) { _, latest in
            // Metadata correction keeps the same story and timer position.
            stories = stories.map { shown in
                guard let updated = latest.first(where: { $0.id == shown.id }) else { return shown }
                var copy = shown
                copy.accessibilityText = updated.accessibilityText
                return copy
            }
        }
        .sheet(isPresented: $isShowingReplies) { repliesSheet }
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
        .onDisappear { videoPlayback.stop() }
        .paeoniaShareSheet(item: $shareable)
        // The cover hides the app's banner, so show it here too.
        .paeoniaBanner(bannerCenter)
    }

    // MARK: - Layout

    /// One touch layer for the whole story. A tap on the left third goes back and anywhere
    /// else goes forward. Holding pauses the story until the finger lifts. Dragging down
    /// closes it. One gesture tells these apart, because separate tap, hold and drag
    /// gestures compete for the same touch.
    private func tapZones(for story: Story) -> some View {
        GeometryReader { proxy in
            Color.clear
                .contentShape(Rectangle())
                .gesture(touchGesture(width: proxy.size.width))
        }
        // One VoiceOver element with next and previous actions stands in for the gesture.
        .accessibilityElement()
        .accessibilityLabel(Text(.storiesViewerPhotoAccessibility(people.name(of: story))))
        .accessibilityValue(Text(verbatim: mediaDescription(of: story)))
        .accessibilityAction(named: Text(.storiesViewerNext)) { goForward() }
        .accessibilityAction(named: Text(.storiesViewerPrevious)) { goBack() }
    }

    private func mediaDescription(of story: Story) -> String {
        guard story.isVideo else { return PhotoDescription.label(story.accessibilityText) }
        return VideoBadge.accessibilityLabel(durationMs: story.durationMs, description: story.accessibilityText)
    }

    private func overlay(for story: Story) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            StoryViewerTopBar(
                story: story, people: people, mode: content.mode,
                count: stories.count, index: index, progress: playsOnItsOwn ? progress : 1,
                onShare: { shareable = StoryShare.shareable(for: story, people: people) },
                onClose: { dismiss() }
            )
            if showsControls { navigationControls }
            MediaAlternativeReadout(
                text: story.accessibilityText, isVoice: false,
                editingTarget: people.isOwn(story) ? .story(storyID: story.id) : nil,
                isCompact: true, onPresentationChanged: { isReadingDescription = $0 }
            )
            .padding(.horizontal, PaeoniaSpacing.space12)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16))
            Spacer(minLength: 0)
            if let caption = story.caption {
                Text(caption)
                    .font(PaeoniaTypography.bodyEmphasis)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, PaeoniaSpacing.space16)
                    .padding(.vertical, PaeoniaSpacing.space12)
                    .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16))
            }
            VStack(spacing: PaeoniaSpacing.space12) {
                StoryReactionBar(story: story, people: people)
                if people.isOwn(story) {
                    ownFooter(for: story)
                } else if chatContext.isAvailable {
                    replyBar(for: story)
                }
            }
            .padding(PaeoniaSpacing.space8)
            .background(.black.opacity(0.75), in: RoundedRectangle(cornerRadius: PaeoniaRadius.radius16))
            .paeoniaBannerBottomEdge()
        }
        .padding(.horizontal, PaeoniaSpacing.space16)
        .padding(.top, PaeoniaSpacing.space8)
        .padding(.bottom, PaeoniaSpacing.space16)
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
        HStack(spacing: PaeoniaSpacing.space12) {
            Label {
                Text(
                    story.seenAt == nil
                        ? .storiesViewerNotSeen(people.partnerName)
                        : .storiesViewerSeen(people.partnerName)
                )
            } icon: {
                Image(systemName: story.seenAt == nil ? "eye.slash" : "eye")
                    .accessibilityHidden(true)
            }
            .font(PaeoniaTypography.caption)
            .foregroundStyle(.white.opacity(0.85))
            Spacer(minLength: 0)
            if hasConversation(for: story) {
                StoryRepliesButton(isUnread: hasUnreadReply(for: story), action: openReplies)
            }
            if let onAddStory, content.mode == .home {
                StoryViewerIconButton(systemImage: "plus", label: .storiesHomeAddAccessibility, action: onAddStory)
            }
            StoryViewerIconButton(systemImage: "trash", label: .storiesViewerDeleteAction) {
                isConfirmingDelete = true
            }
            .disabled(isDeleting)
        }
    }

    private func touchGesture(width: CGFloat) -> some Gesture {
        // The viewer moves with the drag, so measure outside its moving coordinate space.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isTouching) { _, state, _ in state = true }
            .onChanged { value in
                if touchStart == nil { touchStart = .now }
                if dragOffset > 0 {
                    dragOffset = max(0, value.translation.height)
                } else if value.translation.height > Self.touchSlop,
                          value.translation.height > abs(value.translation.width) {
                    dragOffset = value.translation.height
                }
            }
            .onEnded { value in
                let heldFor = touchStart.map { Date.now.timeIntervalSince($0) } ?? 0
                touchStart = nil
                if value.translation.height > Self.closeDistance
                    || value.predictedEndTranslation.height > Self.closeDistance * 2 {
                    dismiss()
                    return
                }
                withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
                // A tap while the keyboard is up puts it away instead of moving on.
                if isReplyFocused {
                    isReplyFocused = false
                    return
                }
                let moved = hypot(value.translation.width, value.translation.height)
                guard moved < Self.touchSlop, heldFor < Self.holdDuration else { return }
                if value.startLocation.x < width / 3 {
                    goBack()
                } else {
                    goForward()
                }
            }
    }

    // MARK: - Actions

    private struct TimerKey: Equatable {
        let storyID: UUID?
        let mediaShown: Bool
        let isPaused: Bool
        let playsOnItsOwn: Bool
        let isAppActive: Bool
    }

    /// Fills the current bar while the photo shows, then moves on. Starts again from
    /// where it was after the delete question closes. A video plays while nothing pauses
    /// the story, and its bar follows the video's time.
    private func runTimer() async {
        guard let story, isMediaShown else { return }
        if story.isVideo {
            await runVideo()
            return
        }
        guard playsOnItsOwn, !isPaused else { return }
        while progress < 1 {
            try? await Task.sleep(for: .seconds(Self.tick))
            guard !Task.isCancelled else { return }
            progress = min(progress + Self.tick / Self.storyDuration, 1)
        }
        goForward()
    }

    private func runVideo() async {
        let plays = !isPaused && scenePhase == .active
        videoPlayback.setPlaying(plays)
        guard plays, playsOnItsOwn else { return }
        while !videoPlayback.hasEnded {
            progress = videoPlayback.progress
            try? await Task.sleep(for: .seconds(Self.tick))
            guard !Task.isCancelled else { return }
        }
        progress = 1
        goForward()
    }

    private func goForward() {
        if index + 1 < stories.count {
            index += 1
        } else {
            dismiss()
        }
    }

    private func goBack() {
        if index > 0 {
            index -= 1
        } else {
            progress = 0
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
            dismiss()
        } else if let shownID, shownID != story.id, let shown = stories.firstIndex(where: { $0.id == shownID }) {
            index = shown
        } else {
            index = min(index, stories.count - 1)
        }
    }
}

// MARK: - Holding and the next story

private extension StoryViewer {
    var nextStory: Story? {
        stories.indices.contains(index + 1) ? stories[index + 1] : nil
    }

    /// A finger held still on the story clears the bars off the photo until it lifts.
    func trackHold() async {
        guard touchStart != nil else {
            setHolding(false)
            return
        }
        try? await Task.sleep(for: .seconds(Self.holdDuration))
        guard !Task.isCancelled, dragOffset == 0, !isReplyFocused else { return }
        setHolding(true)
    }

    func setHolding(_ holding: Bool) {
        guard isHolding != holding else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isHolding = holding }
    }

    /// Downloads a story ahead of time, so a tap forward finds it ready instead of a spinner.
    static func warm(_ story: Story) async {
        if story.isVideo {
            _ = try? await VideoFileCache.shared?.fileURL(for: story.mediaAssetID, priority: .poster)
        } else if MemoryImageDecoding.cachedImage(
            for: story.mediaAssetID, maxPixelSize: StoryPhotoView.maxPixelSize
        ) == nil {
            _ = await StoryPhotoView.download(story.mediaAssetID)
        }
    }
}
