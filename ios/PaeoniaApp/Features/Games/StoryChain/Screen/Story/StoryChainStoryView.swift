import SwiftUI

/// The story page and what sits under it. One view covers writing, waiting,
/// naming and the finished story, so the page stays in place when the turn
/// passes and only the bottom changes.
///
/// - Writing and waiting. The page is anchored to the bottom of its scroll view,
///   so the newest line and the writer's field stay in sight.
/// - Finished. `StoryChainRevealTimeline` plays the reveal: the old bottom fades
///   out, the page scrolls to the top, the title writes itself in and petals burst
///   from it, and the byline, flower, counts and button arrive one after another.
///   A tap jumps to the settled state.
struct StoryChainStoryView: View {
    let viewModel: StoryChainViewModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOverEnabled
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.verticalSizeClass) private var verticalSizeClass
    @State private var reveal = StoryChainRevealTimeline()
    @State private var position: ScrollPosition
    @State private var readingEarlierLines = false
    @State private var showsDareSheet = false
    /// A finished story the person opens cold reads from its top. One they just
    /// wrote starts at the bottom, where they were.
    @State private var opensAtTop: Bool

    init(viewModel: StoryChainViewModel) {
        self.viewModel = viewModel
        let finished: Bool
        if case .finished = viewModel.phase {
            finished = true
        } else {
            finished = false
        }
        _opensAtTop = State(initialValue: finished)
        _position = State(initialValue: ScrollPosition(edge: finished ? .top : .bottom))
    }

    var body: some View {
        // Measure the writer's controls in the same layout pass as the page. The scroll view
        // can then anchor its last paragraph in the space above Send, including during a drag.
        VStack(spacing: 0) {
            if viewModel.canSendLiveReaction {
                GameLiveReactionButtons(isAvailable: true, identifierPrefix: "storyChain") {
                    viewModel.sendLiveReaction($0)
                }
                .padding(.vertical, PaeoniaSpacing.space8)
                .transition(.opacity)
            }
            scrollingPage
            composerBar
                .paeoniaBannerBottomEdge(isActive: viewModel.bottomPhase == .writing)
        }
        .partnerOverlayRegion(.writing, isActive: viewModel.bottomPhase == .writing || viewModel.bottomPhase == .naming)
        .animation(reduceMotion ? nil : PaeoniaMotion.meaningfulMoment, value: viewModel.bottomPhase)
        .paeoniaBottomBar(spacing: 0) {
            if !scrollsControls {
                StoryChainActionBar(viewModel: viewModel, reveal: reveal)
            }
        }
        .favoriteToolbarItem(finishedStoryTarget, identifier: "storyChain.star")
        .paeoniaShareToolbar(finishedShareable, identifier: "storyChain.share")
        .gameMenuInvite(
            invite: isPartnersTurn ? viewModel.invite : .hidden,
            partnerName: viewModel.partnerName,
            send: viewModel.sendInvite,
            identifier: "storyChain.invite"
        )
        .sheet(isPresented: $showsDareSheet) {
            StoryChainDareSheet(viewModel: viewModel)
                .analyticsScreen("story_chain_dare")
        }
        .onChange(of: viewModel.phase, initial: true) { _, new in
            phaseChanged(to: new)
        }
        .onChange(of: reduceMotion || voiceOverEnabled) { _, settles in
            if settles { reveal.stop() }
        }
        .onChange(of: reveal.scrolledToTop) { _, isAtTop in
            guard isAtTop, !opensAtTop, !readingEarlierLines else { return }
            // Fast at first, then a long settle onto the title, so the page reads as
            // going back to its start instead of a jump.
            withAnimation(reduceMotion || voiceOverEnabled ? nil : Self.scrollToTop) {
                position.scrollTo(edge: .top)
            }
        }
        .onChange(of: viewModel.page.lines.last?.id) { _, _ in
            announceNewPartnerLine()
        }
        .onDisappear { reveal.stop() }
    }

    private static let scrollToTop = Animation.spring(duration: 0.6, bounce: 0)

    /// Leave room above the keyboard for the line being written. Send stays at hand.
    private var scrollsControls: Bool {
        dynamicTypeSize.isAccessibilitySize || verticalSizeClass == .compact
    }

    // MARK: Page

    private var scrollingPage: some View {
        // The tap that skips the reveal is for sighted people. VoiceOver never plays the reveal.
        // swiftlint:disable:next accessibility_trait_for_button
        StoryChainPageScroll {
            page
                .padding(.top, PaeoniaSpacing.space32)
                .padding(.bottom, viewModel.bottomPhase == .writing ? PaeoniaSpacing.space8 : PaeoniaSpacing.space24)
            if scrollsControls {
                StoryChainActionBar(viewModel: viewModel, reveal: reveal)
            }
        }
        .scrollEdgeEffectStyle(.soft, for: .top)
        .mask { pageMask }
        .scrollPosition($position)
        .defaultScrollAnchor(opensAtTop ? .top : .bottom, for: .initialOffset)
        .defaultScrollAnchor(keepsBottom && !readingEarlierLines ? .bottom : .top, for: .sizeChanges)
        .defaultScrollAnchor(.top, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
        .scrollDismissesKeyboard(.interactively)
        .onScrollPhaseChange { old, phase, context in
            if phase == .tracking || phase == .interacting {
                readingEarlierLines = true
            } else if phase == .idle, old == .tracking || old == .interacting || old == .decelerating {
                let geometry = context.geometry
                let end = geometry.contentSize.height + geometry.contentInsets.bottom
                readingEarlierLines = end - geometry.bounds.maxY > PaeoniaSpacing.space8
            }
        }
        .simultaneousGesture(
            TapGesture().onEnded { reveal.skip() },
            including: reveal.canSkip ? .all : .subviews
        )
    }

    /// A scroll edge below the reaction row or the navigation bar. The mask
    /// already starts in the safe area, even when the page scrolls under it.
    private var pageMask: some View {
        VStack(spacing: 0) {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black.opacity(0.15), location: 0.35),
                    .init(color: .black, location: 1),
                ],
                startPoint: .top, endPoint: .bottom
            )
            .frame(height: PaeoniaSpacing.space32)
            Color.black
        }
    }

    private var page: some View {
        StoryChainPageView(
            content: viewModel.page,
            eyebrow: eyebrow,
            title: viewModel.finished?.title,
            titleProgress: reveal.titleProgress,
            titleBloomStart: reveal.bloomStart,
            byline: byline,
            isBylineShown: reveal.bylineShown,
            youLabel: String(localized: .storyChainPageYou),
            openingLabel: String(localized: .storyChainPageOpening),
            onArrivalFinished: { viewModel.arrivalFinished(lineID: $0) },
            lineInfo: { line in lineInfo(for: line) },
            trailing: {
                if scrollsControls, viewModel.bottomPhase == .writing {
                    StoryChainWritingOptions(viewModel: viewModel) { showsDareSheet = true }
                }
                StoryChainStoryBottom(viewModel: viewModel, reveal: reveal, departingPhase: departingPhase)
            }
        )
    }

    private var eyebrow: Text {
        guard let number = viewModel.story?.story.storyNumber else { return Text(verbatim: "") }
        return Text(.storyChainStoryNumber(number))
    }

    private var byline: Text? {
        viewModel.finished.map { finished in
            Text(.storyChainFinishedByline(
                viewModel.partnerName,
                finished.finishedAt.formatted(.dateTime.month(.abbreviated).day())
            ))
        }
    }

    @ViewBuilder
    private func lineInfo(for line: StoryChainPageLine) -> some View {
        if let info = viewModel.lineInfo(for: line.id) {
            let participants = viewModel.participants
            StoryChainLineInfoPopover(
                name: info.isMine ? String(localized: .storyChainPageYou) : info.authorName,
                isMine: info.isMine,
                mediaAssetID: info.isMine ? participants.currentPhotoAssetID : participants.partnerPhotoAssetID,
                createdAt: info.createdAt,
                usedDare: info.usedDare
            )
        }
    }

    // MARK: Composer bar

    /// Send stays immediately above the keyboard while the draft grows in the scroll view.
    private var composerBar: some View {
        ZStack {
            if viewModel.bottomPhase == .writing {
                StoryChainComposerBar(viewModel: viewModel, showsOptions: !scrollsControls) {
                    showsDareSheet = true
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(reduceMotion ? nil : PaeoniaMotion.cardReveal, value: viewModel.bottomPhase == .writing)
    }

    // MARK: Star

    /// The story the star is for. It arrives with the button, at the end of the reveal.
    private var finishedStoryTarget: FavoriteTarget? {
        if case let .finished(storyID) = viewModel.phase, reveal.actionsShown {
            return .storyChainStory(storyID)
        }
        return nil
    }

    /// The share button arrives with the star, once the reveal has shown the title.
    private var finishedShareable: PaeoniaShareable? {
        guard case .finished = viewModel.phase, reveal.actionsShown, let finished = viewModel.finished else {
            return nil
        }
        return StoryChainShare.shareable(
            title: finished.title,
            number: finished.storyNumber,
            content: viewModel.page
        )
    }

    /// The invite shows while the partner writes a line or names the story.
    private var isPartnersTurn: Bool {
        viewModel.phase == .waitingForLine || viewModel.phase == .waitingForName
    }

    // MARK: Anchoring

    /// The page grows at the bottom while the story is written. Once the reveal
    /// scrolled to the top, it grows downward from there.
    private var keepsBottom: Bool {
        guard case .finished = viewModel.phase else { return true }
        return !reveal.scrolledToTop
    }

    // MARK: VoiceOver

    /// A line from the partner writes itself into the page. VoiceOver reads it out
    /// as it lands, because the focus is on the field or the controls.
    private func announceNewPartnerLine() {
        guard voiceOverEnabled, let line = viewModel.page.lines.last, !line.isMine else { return }
        AccessibilityNotification.Announcement(
            StoryChainPageText.spokenText(for: line, youLabel: String(localized: .storyChainPageYou))
        ).post()
    }

    // MARK: Reveal

    /// The bottom a finished story replaces, which stays until the reveal scrolls
    /// to the top. The person who named the story had the title field, and the
    /// one who wrote the last line had the wait. A story opened cold has none.
    private var departingPhase: StoryChainPhase? {
        guard !opensAtTop, let finished = viewModel.finished else { return nil }
        return finished.isNamer ? .naming : .waitingForName
    }

    private func phaseChanged(to phase: StoryChainPhase) {
        guard case let .finished(storyID) = phase else { return }
        reveal.begin(storyID: storyID, reduceMotion: reduceMotion || voiceOverEnabled)
    }
}
