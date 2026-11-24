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
    /// What the person tapped to open the stories. The viewer grows out of it and closes back
    /// into it. Nil, as for a push or under Reduce Motion, keeps the cover's own transition.
    var source: StoryViewerSource?
}

/// Full-screen stories. A tap on the right goes forward, a tap on the left goes back,
/// a swipe up opens the story's chat, and a swipe down closes. Opening the partner's story
/// marks it seen. On your own story you can see whether your partner opened it, add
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
    /// 0 to 1 through the current story on Home. A video's follows its playback.
    @State private var progress: Double = 0
    @State private var isAutoAdvancePaused = false
    /// The story whose photo or first video frame showed. The timer waits for it.
    @State private var shownPhotoID: UUID?
    @State private var videoPlayback = StoryVideoPlayback()
    @State var dragOffset: CGFloat = 0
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
    @GestureState private var isTouching = false
    /// When the finger came down on the story, while it is down.
    @State private var touchStart: Date?
    @State private var isHolding = false
    @State private var isConfirmingDelete = false
    @State private var isDeleting = false
    @State private var isReadingDescription = false
    @State private var shareable: PaeoniaShareable?
    /// The height of the reply field or your own story's buttons under the story.
    @State private var bottomBarHeight: CGFloat = 0
    /// The replies to the story on screen, and whether their chat is open over the story.
    @State var replies: StoryReplies
    @State var isShowingReplies = false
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
    /// The latest safe area, keyboard or not. It becomes `safeFrame` once no keyboard can be up,
    /// or at once when the window changes size, which a keyboard never does.
    @State private var measuredFrame = CGRect.zero
    @FocusState var isReplyFocused: Bool
    @Environment(\.threadChatContext) var chatContext
    @Environment(\.dismiss) var dismiss
    @Environment(\.accessibilityEnabled) private var assistiveTechnologyEnabled
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) var voiceOverEnabled
    @Environment(\.horizontalSizeClass) var horizontalSizeClass
    @Environment(\.verticalSizeClass) var verticalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @AccessibilityPresentation(.controls) private var showsControls
    @Environment(PaeoniaBannerCenter.self) var bannerCenter

    private static let storyDuration: Double = 6
    private static let tick: Double = 0.05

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
    /// delete is on its way, or the story is growing or closing. A video pauses too.
    private var isPaused: Bool {
        touchStart != nil || isConfirmingDelete || isDeleting || shareable != nil || isReplyFocused || isShowingReplies
            || isReadingDescription || replies.hasUnsentReply || isGrowing || isClosing
    }

    /// A touch held at least this long is a hold, not a tap, so letting go doesn't move on.
    private static let holdDuration: TimeInterval = 0.25
    /// A touch that moved less than this is still a tap or a hold, not a drag.
    private static let touchSlop: CGFloat = 10
    /// Dragging the story down this far closes it.
    private static let closeDistance: CGFloat = 120
    /// Swiping up this far opens the story's chat, as it does on a game.
    private static let chatDistance: CGFloat = 40
    private static let backdropFadeDistance: CGFloat = 360

    /// The photo on screen, once it shows. Nil for a video.
    private var shownPhoto: UUID? {
        guard let story, !story.isVideo, shownPhotoID == story.id else { return nil }
        return story.mediaAssetID
    }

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
            StoryBackdrop(photoID: shownPhoto)
                .opacity(isOpen ? backdropOpacity : 0)
                .ignoresSafeArea()
            if let story {
                page(for: story)
                    .scaleEffect(1 - min(dragOffset, Self.backdropFadeDistance) / 3_000, anchor: .top)
                    .offset(y: dragOffset)
                    .allowsHitTesting(panelChat == nil && isOpen && !isClosing)
                    .accessibilityHidden(panelChat != nil)
            }
            repliesPanel
        }
        .overlay {
            // Read only while no keyboard can be up. A keyboard changes the safe area, and the
            // card must not move or shrink while someone writes a reply or in the chat.
            Color.clear
                .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frame in
                    measuredFrame = frame
                    if !mayHaveKeyboard { safeFrame = frame }
                }
                .allowsHitTesting(false)
        }
        .background {
            Color.clear
                .onGeometryChange(for: CGSize.self) { $0.size } action: { screen = $0 }
                .ignoresSafeArea()
        }
        .onChange(of: mayHaveKeyboard) { _, mayHave in
            if !mayHave { safeFrame = measuredFrame }
        }
        .onChange(of: screen) {
            safeFrame = measuredFrame
            if isPanelRaised { storyShrink = panelShrink }
            growFromSource()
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

    // MARK: - Layout

    /// The story fills the screen, under the status bar and the reply field. Its size comes
    /// from the whole screen and the safe area without a keyboard, so neither the reply's
    /// keyboard nor the chat's moves it. The reply field rides up with the keyboard over the
    /// story, and fades out while the chat is open.
    private func page(for story: Story) -> some View {
        ZStack {
            card(for: story)
                .frame(width: cardFrame.width, height: cardFrame.height)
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

    /// Someone is writing a reply or the chat is open, so a keyboard may change the safe area.
    private var mayHaveKeyboard: Bool {
        isReplyFocused || panelChat != nil
    }

    /// Where the story is on screen: all of it. The chat shrinks it into a card.
    var cardFrame: CGRect {
        CGRect(origin: .zero, size: screen)
    }

    /// The story's bars stay clear of the status bar at the top and of the reply field and
    /// the home indicator at the bottom.
    private var chromeInsets: EdgeInsets {
        EdgeInsets(
            top: safeFrame.minY + PaeoniaSpacing.space4, leading: 0,
            bottom: max(0, screen.height - safeFrame.maxY) + bottomBarHeight + 2 * PaeoniaSpacing.space8,
            trailing: 0
        )
    }

    private func card(for story: Story) -> some View {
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
            overlay(for: story)
                .opacity(chromeOpacity)
            // The story dims while the person writes a reply over it.
            Color.black
                .opacity(isReplyFocused ? 0.5 : 0)
                .animation(PaeoniaMotion.stateChange, value: isReplyFocused)
                .allowsHitTesting(false)
        }
        .background(.white.opacity(0.06))
        .clipShape(.rect(cornerRadius: PaeoniaRadius.radius24, style: .continuous))
    }

    /// The bars and text fade while a finger holds the story, and as its chat slides up and
    /// back down.
    private var chromeOpacity: Double {
        (isHolding && !showsControls) || isPanelRaised || !isOpen ? 0 : 1
    }

    @ViewBuilder
    private func bottomBar(for story: Story) -> some View {
        if people.isOwn(story) {
            ownFooter(for: story)
        } else if chatContext.isAvailable {
            replyBar(for: story)
        }
    }

    /// One touch layer for the whole story. A tap on the left third goes back and anywhere
    /// else goes forward. Holding pauses the story until the finger lifts. Dragging down or
    /// swiping right closes it and swiping up opens its chat. One gesture tells these apart, because
    /// separate tap, hold and drag gestures compete for the same touch.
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
        // VoiceOver can't swipe up, so the chat opens from here too.
        .accessibilityAction(named: Text(.storiesViewerRepliesOpenAccessibility)) { openReplies() }
    }

    private func mediaDescription(of story: Story) -> String {
        guard story.isVideo else { return PhotoDescription.label(story.accessibilityText) }
        return VideoBadge.accessibilityLabel(durationMs: story.durationMs, description: story.accessibilityText)
    }

    /// The bars and header at the top of the card, and the caption and reactions at its
    /// bottom, each over a shade that keeps the white on it readable on any photo.
    private func overlay(for story: Story) -> some View {
        VStack(spacing: PaeoniaSpacing.space12) {
            StoryViewerTopBar(
                story: story, people: people, mode: content.mode,
                count: stories.count, index: index, progress: playsOnItsOwn ? progress : 1,
                onShare: { shareable = StoryShare.shareable(for: story, people: people) },
                onClose: { close() }
            )
            if showsControls { navigationControls }
            MediaAlternativeReadout(
                text: story.accessibilityText, isVoice: false,
                // A story still sending is not on the server, so its description can't change yet.
                editingTarget: people.isOwn(story) && !story.isSending ? .story(storyID: story.id) : nil,
                isCompact: true, onPresentationChanged: { isReadingDescription = $0 }
            )
            .padding(.horizontal, PaeoniaSpacing.space12)
            .background(.black.opacity(0.6), in: Capsule())
            Spacer(minLength: 0)
            if let caption = story.caption {
                Text(caption)
                    .font(PaeoniaTypography.sectionTitle)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .shadow(color: .black.opacity(0.5), radius: 4, y: 1)
                    .padding(.horizontal, PaeoniaSpacing.space8)
            }
            StoryReactionBar(story: story, people: people)
        }
        .padding(PaeoniaSpacing.space12)
        .padding(chromeInsets)
        .background {
            VStack(spacing: 0) {
                StoryScrim(edge: .top).frame(height: 140 + chromeInsets.top)
                Spacer(minLength: 0)
                StoryScrim(edge: .bottom).frame(height: 220 + chromeInsets.bottom)
            }
        }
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
        let status = ownStatus(of: story)
        return HStack(spacing: PaeoniaSpacing.space8) {
            Label {
                Text(status.text)
            } icon: {
                Image(systemName: status.symbol)
                    .accessibilityHidden(true)
            }
            .font(PaeoniaTypography.body)
            .foregroundStyle(.white.opacity(0.85))
            .padding(.leading, PaeoniaSpacing.space4)
            Spacer(minLength: 0)
            if hasConversation(for: story) {
                StoryRepliesButton(isUnread: hasUnreadReply(for: story), action: openReplies)
            }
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

    /// Whether the partner opened your story, or that it is still on its way to the server.
    private func ownStatus(of story: Story) -> (text: LocalizedStringResource, symbol: String) {
        if story.isSending { return (.dailyChatStatusSending, "arrow.up.circle") }
        if story.seenAt == nil { return (.storiesViewerNotSeen(people.partnerName), "eye.slash") }
        return (.storiesViewerSeen(people.partnerName), "eye")
    }

    private func touchGesture(width: CGFloat) -> some Gesture {
        // The viewer moves with the drag, so measure outside its moving coordinate space.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isTouching) { _, state, _ in state = true }
            .onChanged { value in
                if touchStart == nil { touchStart = .now }
                if dragOffset == 0, opensChat(value, ended: false) {
                    openReplies()
                } else if dragOffset > 0 {
                    dragOffset = max(0, value.translation.height)
                } else if value.translation.height > Self.touchSlop,
                          value.translation.height > abs(value.translation.width) {
                    dragOffset = value.translation.height
                }
            }
            .onEnded { touchEnded($0, width: width) }
    }

    /// A drag far or fast enough down or right closes the story, as a swipe right closes a chat,
    /// and one up opens its chat. A tap goes back on the left third and forward anywhere else.
    private func touchEnded(_ value: DragGesture.Value, width: CGFloat) {
        let heldFor = touchStart.map { Date.now.timeIntervalSince($0) } ?? 0
        touchStart = nil
        if value.translation.height > Self.closeDistance
            || value.predictedEndTranslation.height > Self.closeDistance * 2
            || (value.translation.width > Self.touchSlop
                && ThreadChatPanGestureResolver.shouldTriggerNavigationBack(
                    translation: value.translation, velocity: value.velocity
                )) {
            close()
            return
        }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) { dragOffset = 0 }
        if opensChat(value, ended: true) {
            openReplies()
            return
        }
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

    /// The finger moved mostly up, past the slop of a tap, and far enough to open the chat. A quick
    /// flick up can end before it has gone the distance, so at the end its speed counts too.
    private func opensChat(_ value: DragGesture.Value, ended: Bool) -> Bool {
        let up = -value.translation.height
        guard up > Self.touchSlop, up > abs(value.translation.width) * 1.5 else { return false }
        return ended ? -value.predictedEndTranslation.height >= Self.chatDistance * 2 : up >= Self.chatDistance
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
            close()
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
            // The story is gone, so nothing is left to shrink into its source.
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
