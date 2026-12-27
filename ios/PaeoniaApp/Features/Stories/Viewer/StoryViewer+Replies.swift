import SwiftUI

/// Replying to a story and reading the replies. Both happen in the story's chat
/// (`StoryReplies`), the same chat view and send queue as a memory's comments.
///
/// On an upright iPhone the chat opens as a panel under the story, the way a game's chat
/// opens under the game (`GameChatPanel`): the story shrinks above it, and a tap on the
/// story or a drag down goes back to the story. A wide window and a landscape phone get a sheet.
extension StoryViewer {
    /// The share of the screen's height the panel takes, as under a game.
    private static let panelFraction: CGFloat = 0.64
    /// The room between the small story, the status bar and the panel.
    private static let storyPadding = PaeoniaSpacing.space8

    func replyBar(for story: Story) -> some View {
        StoryReplyBar(
            partnerName: people.partnerName,
            hasUnreadReply: hasUnreadReply(for: story),
            isEnabled: replies.chat?.subject == .story(story.id),
            action: { openReplies(writing: true) }
        )
    }

    /// Beside the other buttons on your own story. A story still sending has no chat, so the button
    /// waits in its place.
    func repliesButton(for story: Story) -> some View {
        let hasConversation = hasConversation(for: story)
        return StoryRepliesButton(
            partnerName: people.partnerName, hasConversation: hasConversation, isUnread: hasUnreadReply(for: story),
            action: { openReplies(writing: !hasConversation && replies.chat?.messages.isEmpty == true) }
        )
        .disabled(story.isSending)
    }

    /// Someone has written in this story's chat.
    func hasConversation(for story: Story) -> Bool {
        chatContext.summaries?.summary(for: .story(story.id)) != nil
    }

    func hasUnreadReply(for story: Story) -> Bool {
        chatContext.summaries?.isUnread(.story(story.id)) ?? false
    }

    /// Opens the chat of the story on screen. The first story of a push about a reply opens
    /// its replies too.
    func loadReplies(for story: Story) async {
        guard !isClosing, self.story?.id == story.id else { return }
        await replies.load(for: story, header: .story(story, people: people), context: chatContext)
        if !Task.isCancelled, content.showsReplies, !didOpenRequestedReplies, !isClosing,
           self.story?.id == story.id, replies.chat?.subject == .story(story.id) {
            didOpenRequestedReplies = true
            repliesOpenedWithStory = true
            isShowingReplies = true
        }
    }

    /// Opens the chat of the story on screen. `writing` puts the cursor in its composer as it opens.
    func openReplies(writing: Bool = false) {
        guard let story, replies.chat?.subject == .story(story.id), !isShowingReplies, !isClosing else { return }
        focusesComposerOnOpen = writing
        repliesOpenedWithStory = false
        isShowingReplies = true
    }

    /// The chat is on screen now, so its composer can take the focus it was opened for.
    private func focusComposerIfAsked(_ chat: ThreadChatViewModel) {
        guard focusesComposerOnOpen else { return }
        focusesComposerOnOpen = false
        DispatchQueue.main.async {
            guard isShowingReplies, !isClosing, replies.chat === chat else { return }
            chat.composerFocusRequest += 1
        }
    }

    /// The close button, a swipe right and VoiceOver's escape go back to where the person was
    /// before the chat: the story, or the screen that opened the story with its chat.
    func closeReplies() {
        if repliesOpenedWithStory {
            close()
        } else {
            isShowingReplies = false
        }
    }

    @ViewBuilder
    var repliesSheet: some View {
        if let chat = replies.chat {
            // The story is under the sheet, so its header card closes the sheet.
            ThreadChatScreen(
                viewModel: chat,
                presentation: .sheet,
                onOpenHeader: { isShowingReplies = false },
                onClose: closeReplies
            )
            .onAppear { focusComposerIfAsked(chat) }
            .analyticsScreen("story_replies")
        }
    }

    // MARK: - The panel

    var isPanel: Bool {
        horizontalSizeClass == .compact && verticalSizeClass == .regular
    }

    private var panelHeight: CGFloat {
        screen.height * Self.panelFraction
    }

    private var slide: Animation? {
        reduceMotion ? nil : PaeoniaMotion.panelSlide
    }

    /// The panel at the bottom of the whole screen, where it keeps its place when the
    /// keyboard opens inside it.
    @ViewBuilder
    var repliesPanel: some View {
        if let panelChat {
            ZStack(alignment: .bottom) {
                // A tap on the story goes back to it.
                Color.clear
                    .contentShape(Rectangle())
                    .onTapGesture { isShowingReplies = false }
                    .accessibilityHidden(true)
                ChatPanelSurface(viewModel: panelChat, dragDown: { isShowingReplies = false }, close: closeReplies)
                    .frame(height: panelHeight)
                    .modifier(PanelSlide(offset: isPanelRaised ? 0 : panelHeight))
                    .onAppear { focusComposerIfAsked(panelChat) }
                    .analyticsScreen("story_replies")
            }
            .ignoresSafeArea()
        }
    }

    /// The card as large as it fits between the status bar and the panel. The bar under it
    /// has gone by then.
    var panelShrink: StoryShrink {
        let roomTop = safeFrame.minY + Self.storyPadding
        let room = screen.height - panelHeight - Self.storyPadding - roomTop
        let card = cardFrame
        guard room > 0, card.height > 0 else { return StoryShrink() }
        return StoryShrink(scale: min(room / card.height, 1), lift: roomTop - card.minY)
    }

    /// Builds the chat under the screen's bottom edge, then slides it up one turn later.
    /// A panel on its way down turns round.
    func raisePanel() {
        guard let chat = replies.chat else {
            isShowingReplies = false
            return
        }
        if zoom.isZoomed { zoom.controls.fit() }
        storyShrink = panelShrink
        panelChat = chat
        DispatchQueue.main.async {
            guard isShowingReplies, isPanel, !isClosing, panelChat === chat else { return }
            withAnimation(slide) { isPanelRaised = true }
            AccessibilityNotification.ScreenChanged().post()
        }
    }

    /// Slides the panel down and then takes the chat out. A rotation ends up here too, when
    /// the sheet takes over the chat.
    func lowerPanel() {
        guard panelChat != nil else { return }
        // The chat comes out once the story has stopped growing. Taken out during the spring's
        // last stretch, it made the story skip its last few points.
        withAnimation(slide, completionCriteria: .removed) {
            isPanelRaised = false
        } completion: {
            guard !isPanelRaised, !(isShowingReplies && isPanel) else { return }
            panelChat = nil
            AccessibilityNotification.ScreenChanged().post()
        }
        // The keyboard leaves with the panel, not after it. Dismissed before the panel starts, it
        // made the messages jump down behind it at once.
        PaeoniaKeyboard.dismiss()
    }
}

/// Shrinks the story around its top middle and moves it down by `lift`. As a geometry
/// effect, a video in the story shrinks with the animation instead of jumping.
nonisolated struct StoryShrink: GeometryEffect {
    var scale: CGFloat = 1
    var lift: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(scale, lift) }
        set {
            scale = newValue.first
            lift = newValue.second
        }
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(
            CGAffineTransform(translationX: size.width * (1 - scale) / 2, y: lift).scaledBy(x: scale, y: scale)
        )
    }
}
