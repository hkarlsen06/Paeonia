import SwiftUI

/// Unanswered partner questions stay above the activity-ordered conversations.
struct DailyChallengeScreen: View {
    let viewModel: DailyChallengeViewModel
    /// Namespace for the daily question zoom transition. Today's question and each
    /// answerable row mark themselves as zoom sources in it, so the one tapped appears
    /// to grow into its full-screen answer flow. Once today's question is answered, its
    /// row takes its place, and the flow closes into the row.
    var zoomNamespace: Namespace.ID?
    var focusedQuestionIDs: Binding<[UUID]> = .constant([])
    var chatQuestion: Binding<DailyChallengeQuestion?> = .constant(nil)
    var requestedConversationID: Binding<UUID?> = .constant(nil)
    /// Set by the couple chat's push and deep link. The screen opens the chat and clears it.
    var isCoupleChatRequested: Binding<Bool> = .constant(false)
    var onOpenAnswerFlow: () -> Void = {}
    var onTapStreak: () -> Void = {}
    var onRefresh: (() async -> Void)?
    /// Opens the answer flow for a question opened from its row.
    var onAnswerPartnerQuestion: (DailyChallengeQuestion) -> Void = { _ in }
    var privacySafetyService: (any PrivacySafetyServicing)?
    var privacyOperationProvider: (any SyncClientOperationProviding)?
    var onReportedAndLeft: () -> Void = {}
    /// The memories and stories someone wrote about, each listed as a row for its chat.
    var conversations: [SubjectConversation] = []
    var storyPeople = StoryPeople(currentName: "", partnerName: "")
    /// Shows a story from its chat's header card. Nil leaves the card without a tap.
    var stories: StoriesViewModel?
    /// The Topics card under the daily question, which opens the extra questions.
    var topicsCard: TopicsCardContent?
    var coupleID: UUID?
    var partnerGameKinds: Set<GameKind> = []
    /// Set while Games shows a game, or one waits for this tab's bar to go before Games shows it.
    var hidesTabBarForGame = false

    @Environment(PaeoniaBannerCenter.self) private var bannerCenter
    @Environment(\.accessibilityReduceMotion) var reduceMotion
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.threadChatContext) var chatContext

    /// The earlier days under today's list. Built once the signed-in user is known, and
    /// kept while a chat is open on top of this screen.
    @State var historyViewModel: DailyChallengeHistoryViewModel?
    @State private var highlightedQuestionIDs: Set<UUID> = []
    /// Hides the tab bar while a chat is about to open, before the push starts. Hiding
    /// it from the pushed chat instead would bring it back only after the back swipe
    /// ends. Same approach as Tidex's chat.
    @State var isOpeningChat = false
    /// The memory's, story's or the couple's chat pushed on top of this screen.
    @State var conversationChat: ConversationChatDestination?
    /// The story opened from its chat's header card, over the chat.
    @State private var storyViewer: StoryViewerContent?
    /// A story's chat opened from its row: the story with the chat raised over it, so a
    /// swipe down on the chat shows what it is about.
    @State private var storyChat: StoryViewerContent?
    /// How many conversations the Conversations section builds. More come in near the end.
    @State var recentLimit = PaeoniaPageLimit()

    private var isChatOpen: Bool {
        chatQuestion.wrappedValue != nil || conversationChat != nil
    }

    private var hidesTabBar: Bool {
        isChatOpen || isOpeningChat || hidesTabBarForGame
    }

    var body: some View {
        let content = tabContent
        ScrollViewReader { proxy in
            PaeoniaReadableScroll(alignment: .leading) {
                screenContent(content)
                // Today's card turns into its row behind the answer flow, which closes into
                // the row, so the swap must be done before the flow starts closing. A new
                // day's card still fades in.
                .transaction(value: isDayComplete) { [isDayComplete] in
                    if isDayComplete { $0.animation = nil }
                }
                // Sections and rows fade in and out, and the rest glides to its new place.
                .animation(
                    reduceMotion ? nil : PaeoniaMotion.stateChange,
                    value: sectionLayout(content)
                )
                .padding(.top, PaeoniaSpacing.space12)
                // Leave room above the floating tab bar.
                .padding(.bottom, PaeoniaSpacing.sectionSpacing)
            }
            .onScrollNearEnd(showMore: $recentLimit, of: content.recent.count)
            .refreshable { await refresh() }
            .task(id: focusedQuestionIDs.wrappedValue) {
                await focusQuestionIfNeeded(proxy)
            }
            .task(id: viewModel.participants.currentUserID) {
                await loadEarlierDays()
            }
            // Runs again on every way back here: from a chat, another tab or another app.
            .task(id: scenePhase) { await refreshUnopenedAnswers() }
            // A new day turns yesterday's questions into earlier days.
            .onChange(of: viewModel.snapshot.coupleDayID) {
                Task { await reloadEarlierDays() }
            }
            .onChange(of: historyViewModel?.notice) { _, notice in
                showHistoryBanner(for: notice)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .keepsTabBarBottomInset(whileHidden: hidesTabBar)
        // Nothing here is written in. When the keyboard of the answer flow moved the list, it came
        // to rest half a point down, and iOS drew a line under the bar as for a scrolled list.
        // After the inset above, which would otherwise sit between the list and the keyboard.
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .paeoniaTabBackdrop()
        .clearsDeliveredQuestionTimeReminders()
        .navigationTitle(Text(.mainTabQuestions))
        // On a wide iPad the tabs sit over this title. It would slide in behind them when a chat closes.
        .toolbar(removing: horizontalSizeClass == .regular ? .title : nil)
        .toolbarVisibility(hidesTabBar ? .hidden : .visible, for: .tabBar)
        .onChange(of: isChatOpen) { _, isOpen in
            if !isOpen { isOpeningChat = false }
        }
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            // The streak is sized to match the brand mark and carried in the toolbar's
            // standard background.
            if streakPill.isVisible {
                ToolbarItem(placement: .topBarTrailing) {
                    DailyStreakToolbarLabel(state: streakPill, onTap: onTapStreak)
                }
            }
            PresenceToolbarItem()
        }
        .navigationDestination(item: chatQuestion) { question in
            DailyQuestionChatPage(
                question: question,
                viewModel: viewModel,
                privacySafetyService: privacySafetyService,
                privacyOperationProvider: privacyOperationProvider,
                onReportedAndLeft: onReportedAndLeft
            )
            .id(question.id)
        }
        .requestedConversation(
            id: requestedConversationID, conversations: conversations, isOpening: isOpeningChat, open: openConversation
        )
        .onChange(of: isCoupleChatRequested.wrappedValue, initial: true) { _, isRequested in
            guard isRequested else { return }
            isCoupleChatRequested.wrappedValue = false
            openCoupleChat()
        }
        // Someone who keeps opening Just us with a tap gets one tip about the swipe as it closes.
        .onChange(of: conversationChat?.viewModel.subject) { closed, opened in
            guard closed == .couple, opened == nil, SwipeLessons[.justUs].takeTip() else { return }
            bannerCenter.show(.info(message: String(localized: .chatsCoupleChatSwipeTip), systemImage: "hand.draw"))
        }
        .storyViewerCover(item: $storyChat, stories: stories, people: storyPeople)
        .navigationDestination(item: $conversationChat) { destination in
            ThreadChatScreen(viewModel: destination.viewModel, onOpenHeader: openStoryAction(destination.story))
                .analyticsScreen(Self.analyticsScreenName(of: destination.viewModel.subject.kind))
                .id(destination.id)
                .storyViewerCover(item: $storyViewer, stories: stories, people: storyPeople)
        }
        .onChange(of: viewModel.notice) { _, notice in
            showBanner(for: notice)
        }
    }

    private enum LeadingPart {
        case today, coupleChat, waiting
    }

    /// Today's question has no card around it until it is answered, so nothing with a card stands
    /// over it. Its row then goes under Just us. It moves with the swap, behind the answer flow.
    private var leadingParts: [LeadingPart] {
        isDayComplete ? [.coupleChat, .waiting, .today] : [.today, .coupleChat, .waiting]
    }

    private func screenContent(_ content: QuestionsTabContent) -> some View {
        VStack(alignment: .leading, spacing: PaeoniaSpacing.space20) {
            // By identity, so the answer flow's zoom source stays the same view when it moves.
            ForEach(leadingParts, id: \.self) { part in
                switch part {
                case .today: todaySlot.reportsInView(.today)
                case .coupleChat: coupleChatCard
                case .waiting: waitingSection(content)
                }
            }
            topicsEntry
                .reportsInView(.topics)
            activeGameChats
            conversationSection(content)
            historyStatus
        }
    }

    /// The couple's streak for the toolbar badge, derived from the live server streak.
    private var streakPill: StreakPillState {
        viewModel.streakPill
    }

    /// Whether today's question is answered, so its row stands in the question's place.
    private var isDayComplete: Bool {
        viewModel.homeCardState.kind == .complete
    }

    /// Today's question: as on Us until it is answered, then its chat row. The swap
    /// happens while the answer flow covers the screen. The zoom keeps the view it opened
    /// from, so the source is the slot rather than the question, and the flow closes into the row.
    private var todaySlot: some View {
        let state = viewModel.homeCardState
        return ZStack {
            if !isDayComplete {
                DailyPromptCard(
                    state: DailyChallengeCardState(
                        kind: state.kind, hasPartnerAnsweredToday: state.hasPartnerAnsweredToday
                    ),
                    partnerName: viewModel.participants.partnerName,
                    partnerPhotoAssetID: viewModel.participants.partnerProfilePhotoAssetID,
                    onAnswer: onOpenAnswerFlow
                )
                // It has no card, so it stands a little further from the cards around it.
                .padding(.vertical, PaeoniaSpacing.space12)
                .transition(.opacity)
            } else if let today = viewModel.snapshot.todayQuestion {
                todayRow(.question(today))
            }
        }
        .zoomSource(DailyFlowZoom.questions, in: zoomNamespace, glow: isDayComplete ? 0 : DailyPromptCard.glow)
    }

    /// Pull to refresh reloads today's questions and the earlier days together.
    private func refresh() async {
        async let earlier: Void = reloadEarlierDays()
        if let onRefresh {
            await onRefresh()
        } else {
            await viewModel.reload()
        }
        await earlier
    }

    private func reloadEarlierDays() async {
        await historyViewModel?.load()
    }

    private func refreshUnopenedAnswers() async {
        guard scenePhase == .active else { return }
        await historyViewModel?.refreshUnopenedAnswers()
    }

    /// Builds the earlier-days view model for the signed-in user (once, and again if the
    /// user changes) and loads it when nothing has loaded yet. Leaving for a chat cancels
    /// this task, and coming back finishes the load.
    private func loadEarlierDays() async {
        guard let userID = viewModel.participants.currentUserID else { return }
        let history: DailyChallengeHistoryViewModel
        if let existing = historyViewModel, existing.currentUserID == userID {
            history = existing
        } else {
            history = viewModel.makeHistoryViewModel()
            historyViewModel = history
        }
        guard history.needsLoad else { return }
        await history.load()
    }

    /// Reads the chat from the phone and hides the tab bar, then pushes the chat, so
    /// it opens complete with nothing moving in after.
    func openChat(_ question: DailyChallengeQuestion, newest: Bool = false) {
        guard !isOpeningChat else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isOpeningChat = true }
        Task {
            await viewModel.prepareChat(for: question, focusesNewest: newest)
            await Task.yield()
            chatQuestion.wrappedValue = question
        }
    }

    private func showHistoryBanner(for notice: DailyChallengeHistoryViewModel.Notice?) {
        guard let notice else { return }
        bannerCenter.show(notice.banner)
        historyViewModel?.dismissNotice()
    }

    private func showBanner(for notice: DailyChallengeViewModel.Notice?) {
        guard let notice else { return }
        bannerCenter.show(notice.banner, for: .partnerContent)
        viewModel.dismissNotice()
    }

    /// Scrolls to the first focused question that is in the list and outlines all
    /// of them for a moment.
    @MainActor
    private func focusQuestionIfNeeded(_ proxy: ScrollViewProxy) async {
        let focusedIDs = focusedQuestionIDs.wrappedValue
        guard !focusedIDs.isEmpty else {
            return
        }

        let todayID = isDayComplete ? viewModel.snapshot.todayQuestion?.id : nil
        let shownIDs = Set((tabContent.waitingForYou + tabContent.recent).map(\.id) + [todayID].compactMap(\.self))
        let questionIDs = focusedIDs.filter(shownIDs.contains)
        guard let firstID = questionIDs.first else {
            focusedQuestionIDs.wrappedValue = []
            return
        }

        withAnimation(reduceMotion ? nil : PaeoniaMotion.panelSlide) {
            proxy.scrollTo(firstID, anchor: .center)
            highlightedQuestionIDs = Set(questionIDs)
        }

        // Clearing the focused ids changes this task's id and cancels it, so keep
        // the ids until the highlight time is over.
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled else {
            return
        }

        withAnimation(PaeoniaMotion.stateChange) {
            highlightedQuestionIDs.subtract(questionIDs)
            focusedQuestionIDs.wrappedValue = []
        }
    }
}

extension DailyChallengeScreen {
    @ViewBuilder
    func todayRow(_ row: QuestionsTabRow) -> some View {
        switch row {
        case .question(let question):
            DailyChallengeReadCard(
                question: question,
                participants: viewModel.participants,
                sending: viewModel.sendingPreview(for: question),
                zoomNamespace: zoomNamespace,
                isHighlighted: highlightedQuestionIDs.contains(question.id),
                onAnswer: { onAnswerPartnerQuestion(question) },
                preview: viewModel.conversationPreview(for: question),
                activityDate: question.conversationActivityDate(
                    messageDate: viewModel.threadSummary(for: question.questionID)?.lastMessageAt
                ),
                hasUnreadChat: viewModel.hasUnreadChat(for: question.questionID),
                hasNewPartnerAnswer: viewModel.hasNewPartnerAnswer(question),
                onOpen: { openChat(question, newest: viewModel.hasUnreadChat(for: question.questionID)) },
                topicTitle: topicsCard?.title(of: question)
            )
            .id(question.id)
        case .conversation(let conversation):
            SubjectConversationCard(conversation: conversation, people: storyPeople) {
                openConversation(conversation)
            }
        }
    }

    @ViewBuilder
    private var historyStatus: some View {
        if let historyViewModel {
            switch historyViewModel.state {
            case .loading:
                ProgressView().tint(.paeoniaAccentPrimary).frame(maxWidth: .infinity)
            case .failed(let failure):
                PaeoniaLoadFailureView(failure: failure, offlineMessage: .dailyChallengeHistoryLoadFailedMessage) {
                    Button { Task { await historyViewModel.load() } } label: {
                        Text(.dailyChallengeHistoryRetryButton)
                    }
                    .buttonStyle(PaeoniaPrimaryButtonStyle())
                }
                .task {
                    for await _ in NetworkReconnectSignal.shared.reconnects() {
                        // Its own task, because this view and its task go as soon as the loading starts.
                        Task { await historyViewModel.load() }
                        return
                    }
                }
            case .empty, .content:
                EmptyView()
            }
        }
    }

    /// Opens a memory's or a story's chat the same way: read from the phone first, then pushed.
    func openConversation(_ conversation: SubjectConversation) {
        if case let .game(game) = conversation.subject {
            chatContext.openGameChat?(game.kind, nil, nil)
            return
        }
        if case let .story(story) = conversation.subject, stories != nil {
            storyChat = StoryViewerContent(stories: [story], startIndex: 0, mode: .archive, showsReplies: true)
            return
        }
        guard !isOpeningChat else { return }
        withAnimation(reduceMotion ? nil : PaeoniaMotion.stateChange) { isOpeningChat = true }
        Task {
            guard let chat = await chatContext.makeViewModel(
                subject: conversation.summary.subject,
                header: conversation.header(people: storyPeople)
            ) else {
                isOpeningChat = false
                return
            }
            await Task.yield()
            conversationChat = ConversationChatDestination(conversation: conversation, viewModel: chat)
        }
    }

    private func openStoryAction(_ story: Story?) -> (() -> Void)? {
        guard let story, stories != nil else { return nil }
        return { storyViewer = StoryViewerContent(stories: [story], startIndex: 0, mode: .archive) }
    }

    /// Everything that adds, removes or moves a section or a row, such as the hero
    /// giving way to today's row. The screen animates on it as a whole.
    func sectionLayout(_ content: QuestionsTabContent) -> ChatsSectionLayout {
        ChatsSectionLayout(
            dailyCard: viewModel.homeCardState,
            topics: visibleTopics,
            topicsHook: topicsCard?.hook,
            waiting: content.waitingForYou.map(\.id),
            recent: content.recent.map(\.id),
            quietGames: quietGameKinds,
            history: historyViewModel.map { ChatsSectionLayout.HistoryStatus($0.state) }
        )
    }

    /// The Topics card can arrive after the conversations.
    private var visibleTopics: [TopicSummary] {
        guard let topicsCard, topicsCard.isShown else { return [] }
        return topicsCard.topics
    }

    /// Topics remain reachable above the full conversation history, below unanswered questions.
    /// The card stays small, so the conversations are easy to find.
    @ViewBuilder
    var topicsEntry: some View {
        if let topicsCard, topicsCard.isShown {
            TopicsCard(
                topics: topicsCard.topics,
                hook: topicsCard.hook,
                partnerName: viewModel.participants.partnerName,
                partnerPhotoAssetID: viewModel.participants.partnerProfilePhotoAssetID,
                onOpen: topicsCard.onOpen
            )
            .transition(.opacity)
        }
    }
}

private extension View {
    /// Tells the notification router while enough of this shows that the person sees it change.
    func reportsInView(_ part: QuestionsTabPart) -> some View {
        onScrollVisibilityChange(threshold: 0.4) { isInView in
            if isInView {
                PaeoniaNotificationRouter.shared.questionsInView.insert(part)
            } else {
                PaeoniaNotificationRouter.shared.questionsInView.remove(part)
            }
        }
    }
}

/// Keeps a tab's scroll view at its bottom inset with the tab bar showing, while the
/// bar is hidden. Otherwise the shorter safe area pulls a list scrolled to the end
/// down, and it stays there after the bar comes back.
private struct TabBarBottomInsetModifier: ViewModifier {
    let isTabBarHidden: Bool
    @State private var inset: CGFloat = 0

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.bottom, inset)
            .ignoresSafeArea(.container, edges: .bottom)
            .background {
                Color.clear.onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.bottom } action: { newInset in
                    if !isTabBarHidden { inset = newInset }
                }
            }
    }
}

extension View {
    func keepsTabBarBottomInset(whileHidden isHidden: Bool) -> some View {
        modifier(TabBarBottomInsetModifier(isTabBarHidden: isHidden))
    }

    /// The story viewer over the Chats tab, from a story's chat row or its chat's header.
    fileprivate func storyViewerCover(
        item: Binding<StoryViewerContent?>, stories: StoriesViewModel?, people: StoryPeople
    ) -> some View {
        fullScreenCover(item: item) { content in
            if let stories {
                StoryViewer(content: content, people: people, viewModel: stories)
                    .analyticsScreen("story_viewer")
            }
        }
    }
}
