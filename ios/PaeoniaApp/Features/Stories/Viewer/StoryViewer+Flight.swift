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

/// Where a story viewer grows from: an avatar on Home or a tile in the archive.
struct StoryViewerSource {
    /// In global coordinates.
    let frame: CGRect
    let cornerRadius: CGFloat

    /// Nil for a source not measured yet, which has no size to grow from.
    init?(frame: CGRect, cornerRadius: CGFloat) {
        guard frame.width > 0, frame.height > 0 else { return nil }
        self.frame = frame
        self.cornerRadius = cornerRadius
    }
}

/// Shows or removes a story viewer that has a `source` without the cover's slide, because the
/// viewer runs that move itself. The note screen's cover appears and goes the same way.
func withoutCoverSlide(_ change: () -> Void) {
    var transaction = Transaction()
    transaction.disablesAnimations = true
    withTransaction(transaction, change)
}

extension StoryViewer {
    private static var backdropFadeDistance: CGFloat { 360 }

    var dragScale: CGFloat {
        reduceMotion ? 1 : 1 - min(dragOffset, Self.backdropFadeDistance) / 3_000
    }

    var backdropOpacity: Double {
        max(0, 1 - Double(dragOffset / Self.backdropFadeDistance))
    }

    private var flightMotion: Animation? { reduceMotion || voiceOverEnabled ? nil : PaeoniaMotion.heroMorph }

    /// A preference change can arrive with a growth queued or a close in progress.
    func settleFlight() {
        if isClosing, isLanding {
            removeCover?()
        } else if isGrowing, !isClosing {
            withoutCoverSlide {
                isGrowing = false
                isOpen = true
            }
        }
    }

    /// Grows the story out of its source once the screen has been measured.
    func growFromSource() {
        guard !isOpen, !isClosing, screen.width > 0, screen.height > 0 else { return }
        openedScreen = screen
        // The viewer's first update is heavy. A spring started in it loses its first 0.1 s
        // to that work and jumps, so it starts once that update is on screen.
        DispatchQueue.main.async {
            guard !isOpen, !isClosing else { return }
            withAnimation(flightMotion) { isOpen = true } completion: { isGrowing = false }
        }
    }

    /// The partner's avatar stays where it was until the story is open and its place there is marked.
    func holdAvatarWhileGrowing() async {
        guard let surroundings = callOverlay?.surroundings else { return }
        if isGrowing {
            surroundings.isCoverGrowing = true
        } else if surroundings.isCoverGrowing {
            try? await Task.sleep(for: .milliseconds(50))
            surroundings.isCoverGrowing = false
        }
    }

    /// Every way out of the story. One that grew from a source shrinks back into it from
    /// wherever a drag left it, and only then goes, so the cover's slide never plays.
    func close() {
        guard !isClosing else { return }
        guard content.source != nil, let removeCover, openedScreen == screen, !reduceMotion, !voiceOverEnabled else {
            isClosing = true
            dismiss()
            return
        }
        isClosing = true
        callOverlay?.surroundings.isCoverGrowing = false
        callOverlay?.surroundings.closeFront()
        withAnimation(flightMotion) {
            isOpen = false
            dragOffset = 0
        } completion: {
            removeCover()
        }
        // The fade ends with the shrink, so the avatar or tile shows through as the card lands.
        let fade = PaeoniaMotion.easeOut(duration: PaeoniaMotion.motionFast)
            .delay(PaeoniaMotion.motionMorph - PaeoniaMotion.motionFast - 0.06)
        withAnimation(fade) { isLanding = true }
    }
}

/// Puts the story card on its source while it is not open: scaled to fill the source and cut
/// to its shape. Opening and closing animate between that and the full screen.
struct StoryFlight: ViewModifier {
    let source: StoryViewerSource?
    let screen: CGSize
    let isOpen: Bool
    let isLanding: Bool

    private var isMeasured: Bool {
        screen.width > 0 && screen.height > 0
    }

    private var scale: CGFloat {
        guard let source, isMeasured, !isOpen else { return 1 }
        return max(source.frame.width / screen.width, source.frame.height / screen.height)
    }

    private var maskSize: CGSize {
        guard let source, !isOpen else { return screen }
        return CGSize(width: source.frame.width / scale, height: source.frame.height / scale)
    }

    private var maskRadius: CGFloat {
        guard let source, !isOpen else { return PaeoniaRadius.radius24 }
        return source.cornerRadius / scale
    }

    private var offset: CGSize {
        guard let source, isMeasured, !isOpen else { return .zero }
        return CGSize(width: source.frame.midX - screen.width / 2, height: source.frame.midY - screen.height / 2)
    }

    func body(content: Content) -> some View {
        if source == nil {
            content
        } else {
            content
                .mask {
                    RoundedRectangle(cornerRadius: maskRadius, style: .continuous)
                        .frame(width: maskSize.width, height: maskSize.height)
                }
                .scaleEffect(scale)
                .offset(offset)
                // Before the screen is measured there is no size to grow from.
                .opacity(isMeasured && !isLanding ? 1 : 0)
        }
    }
}

// MARK: - Touch and hold

extension StoryViewer {
    /// A touch held at least this long is a hold, not a tap, so letting go doesn't move on.
    private static let holdDuration: TimeInterval = 0.25
    /// A touch that moved less than this is still a tap or a hold, not a drag.
    private static let touchSlop: CGFloat = 10
    /// Dragging the story down this far closes it.
    private static let closeDistance: CGFloat = 120
    /// Swiping up this far opens the story's chat, as it does on a game.
    private static let chatDistance: CGFloat = 40

    /// One touch layer for the whole story. A tap on the left third goes back and anywhere
    /// else goes forward. Holding pauses the story until the finger lifts. Dragging down or
    /// swiping right closes it and swiping up opens its chat. One gesture tells these apart, because
    /// separate tap, hold and drag gestures compete for the same touch. While the picture is zoomed,
    /// a drag moves it and a tap brings it back to rest.
    func tapZones(for story: Story) -> some View {
        Color.clear
            .contentShape(Rectangle())
            .gesture(touchGesture)
        // One VoiceOver element with next and previous actions stands in for the gesture.
        .accessibilityElement()
        .accessibilityLabel(Text(.storiesViewerPhotoAccessibility(people.name(of: story))))
        .accessibilityValue(Text(verbatim: mediaDescription(of: story)))
        .accessibilityAction(named: Text(.storiesViewerNext)) { goForward() }
        .accessibilityAction(named: Text(.storiesViewerPrevious)) { goBack() }
        .accessibilityActions {
            if replies.chat?.subject == .story(story.id) {
                Button(.storiesViewerRepliesOpenAccessibility) { openReplies() }
            }
        }
    }

    /// The story's words come first. They are part of the picture, so VoiceOver reads them here.
    private func mediaDescription(of story: Story) -> String {
        let media = story.isVideo
            ? VideoBadge.accessibilityLabel(durationMs: story.durationMs, description: story.accessibilityText)
            : PhotoDescription.label(story.accessibilityText)
        guard let caption = story.caption?.trimmedNonEmpty else { return media }
        return "\(caption)\n\(media)"
    }

    var touchGesture: some Gesture {
        // The viewer moves with the drag, so measure outside its moving coordinate space.
        DragGesture(minimumDistance: 0, coordinateSpace: .global)
            .updating($isTouching) { _, state, _ in state = true }
            .onChanged { value in
                if touchStart == nil {
                    touchStart = .now
                    zoom.isPinching = false
                }
                if zoom.ownsTouch {
                    if dragOffset != 0 { moveBack() }
                } else if dragOffset == 0, opensChat(value, ended: false) {
                    openReplies()
                } else if dragOffset > 0 {
                    dragOffset = max(0, value.translation.height)
                } else if value.translation.height > Self.touchSlop,
                          value.translation.height > abs(value.translation.width) {
                    isMoved = true
                    dragOffset = value.translation.height
                }
            }
            .onEnded(touchEnded)
    }

    /// A drag far or fast enough down or right closes the story, as a swipe right closes a chat,
    /// and one up opens its chat. A tap goes back on the left third and forward anywhere else.
    private func touchEnded(_ value: DragGesture.Value) {
        let heldFor = touchStart.map { Date.now.timeIntervalSince($0) } ?? 0
        touchStart = nil
        let isTap = hypot(value.translation.width, value.translation.height) < Self.touchSlop
            && heldFor < Self.holdDuration
        if zoom.ownsTouch {
            if dragOffset != 0 { moveBack() }
            if isTap, !zoom.isPinching { zoom.controls.fit() }
            return
        }
        if value.translation.height > Self.closeDistance
            || value.predictedEndTranslation.height > Self.closeDistance * 2
            || (value.translation.width > Self.touchSlop
                && ThreadChatPanGestureResolver.shouldTriggerNavigationBack(
                    translation: value.translation, velocity: value.velocity
                )) {
            close()
            return
        }
        moveBack()
        if opensChat(value, ended: true) {
            openReplies()
            return
        }
        guard isTap else { return }
        if value.startLocation.x < cardFrame.width / 3 {
            goBack()
        } else {
            goForward()
        }
    }

    /// Back to its place after a drag that didn't close it.
    func moveBack() {
        withAnimation(reduceMotion ? nil : PaeoniaMotion.dragRelease) {
            dragOffset = 0
        } completion: {
            if dragOffset == 0 { isMoved = false }
        }
    }

    /// The finger moved mostly up, past the slop of a tap, and far enough to open the chat. A quick
    /// flick up can end before it has gone the distance, so at the end its speed counts too.
    private func opensChat(_ value: DragGesture.Value, ended: Bool) -> Bool {
        let up = -value.translation.height
        guard up > Self.touchSlop, up > abs(value.translation.width) * 1.5 else { return false }
        return ended ? -value.predictedEndTranslation.height >= Self.chatDistance * 2 : up >= Self.chatDistance
    }

    /// A finger held still on the story clears the bars off the photo until it lifts.
    func trackHold() async {
        guard touchStart != nil else {
            setHolding(false)
            return
        }
        try? await Task.sleep(for: .seconds(Self.holdDuration))
        guard !Task.isCancelled, dragOffset == 0 else { return }
        setHolding(true)
    }

    func setHolding(_ holding: Bool) {
        guard isHolding != holding else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isHolding = holding }
    }
}
