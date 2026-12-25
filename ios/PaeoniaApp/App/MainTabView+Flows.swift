import SwiftUI

/// Which entry card the daily answer flow zooms out of.
enum DailyFlowSource {
    case us
    case questions

    var zoomSourceID: String {
        switch self {
        case .us: DailyFlowZoom.us
        case .questions: DailyFlowZoom.questions
        }
    }
}

/// The daily answer flows, the streak sheets, and notification deep links.
extension MainTabView {
    /// The answer flow is a full-screen cover that zooms out of the card that opened
    /// it (covering the floating tab bar), or opens in place of the screen
    /// (`DailyFlowEntrance`). Reduce Motion drops the zoom for the cover's plain
    /// cross-fade. Each cover mounts the shared banner, because the root's banner
    /// would sit behind it.
    func presentingDailyFlows(on content: some View) -> some View {
        presentingStreakMilestones(on: content)
            // The Home card waits for the flow to close before its seal breaks.
            .environment(\.dailyFlowIsPresented, isAnswerFlowPresented)
            // Home's map credit waits until nothing covers Home.
            .environment(\.homeIsCovered, rootCoversHome || isModalOpen || models.mail.presentation != nil)
            .fullScreenCover(isPresented: $isAnswerFlowPresented, onDismiss: offerNotificationsIfAnswered) {
                dailyAnswerFlow(questionID: nil, onClose: closeAnswerFlow)
                    .onAppear(perform: answerFlowAppeared)
                    .overlay {
                        if case let .inPlace(curtain?) = dailyFlowEntrance {
                            DailyFlowCurtainView(curtain: curtain, waitsForQuestion: curtainWaitsForQuestion)
                        }
                    }
                    .zoomTransition(dailyFlowSource.zoomSourceID, in: zoomNamespace, enabled: !reduceMotion)
                    .environment(bannerCenter)
                    .paeoniaBanner(bannerCenter)
            }
            // A question opened from its own row zooms out of that row.
            .fullScreenCover(
                item: $partnerAnswerQuestion,
                onDismiss: offerNotificationsIfAnswered,
                content: partnerAnswerFlow
            )
            // The streak badge opens the restore offer (broken) from outside the answer flow.
            .sheet(isPresented: $showStreakRestore) {
                StreakRestoreView(
                    viewModel: makeStreakRestoreViewModel(),
                    onClose: { showStreakRestore = false }
                )
                .analyticsScreen("streak_restore")
                .presentationDetents([.large])
                .presentationBackground(.paeoniaSurfacePrimary)
                .paeoniaBanner(bannerCenter)
            }
            // …or the read-only detail sheet when the streak is healthy.
            .sheet(isPresented: $showStreakDetail) {
                StreakDetailView(
                    streak: dailyChallengeViewModel.streak,
                    people: StreakPeople(dailyChallengeParticipants),
                    onClose: { showStreakDetail = false }
                )
                .analyticsScreen("streak_detail")
                .presentationDetents([.large])
                .presentationBackground(.paeoniaSurfacePrimary)
            }
    }

    /// Runs once the cover is gone, so the notification ask can show. It waits for the Us
    /// card's seal moment, and is dropped until the next answer if the person has moved on by
    /// then. The first question the two have both answered gets their flower instead, from
    /// `FirstFlowerObserver`. A couple that never waited for one gets the first day's ending here,
    /// and it always comes.
    private func offerNotificationsIfAnswered() {
        // An answer sent while this cover was up, not earlier in the app's run.
        let closesFirstDay = firstDayQuestionOpenedAt.map { $0 != dailyChallengeViewModel.sendingGeneration } ?? false
        if firstDayQuestionOpenedAt != nil {
            finishFirstDay()
        }
        firstDayQuestionOpenedAt = nil
        guard dailyChallengeViewModel.hasSentAnswer else { return }
        let awaitsPartner = dailyChallengeViewModel.takeAnswerAwaitingPartner()
        // On Chats the flow closes into today's row, with no seal moment to say the answer went in.
        if awaitsPartner, selection.wrappedValue == .questions,
           !dailyChallengeViewModel.homeCardState.hasPartnerAnsweredToday {
            let partnerName = dailyChallengeViewModel.participants.partnerName
            bannerCenter.show(.info(
                message: String(localized: .dailyChallengeAnsweredWaitingToast(partnerName)),
                systemImage: "checkmark.circle"
            ), for: .waitingForAnswer)
        }
        let next = dailyChallengeViewModel.afterSharing(
            awaitsFirstFlower: awaitsFirstFlower, closesFirstDay: closesFirstDay, awaitsPartner: awaitsPartner)
        guard next != .firstFlower else {
            if closesFirstDay { firstFlowerClosesFirstDay = true }
            return
        }
        let interaction = AppInteraction.generation
        Task {
            // Only Us has the card whose seal breaks.
            if selection.wrappedValue == .us { try? await Task.sleep(for: DailyPromptCard.momentLength) }
            if next == .firstDayEnding {
                actions.answeredFirstQuestionTogether(closesFirstDay)
            } else if interaction == AppInteraction.generation {
                offerPrimers(after: .answer(awaitsPartner: awaitsPartner))
            }
        }
    }

    /// The asks after sharing something wait while the couple's first flower is on its way.
    func offerPrimers(after share: PartnerShare) {
        guard dailyChallengeViewModel.afterSharing(awaitsFirstFlower: awaitsFirstFlower) != .firstFlower else { return }
        actions.sentSomethingToPartner(share)
    }

    /// Answering a question opened from its row: a daily question from an earlier day
    /// that the partner answered, or a topic question.
    private func partnerAnswerFlow(for question: DailyChallengeQuestion) -> some View {
        Group {
            if question.isTopicQuestion {
                topicAnswerSession(for: question)
            } else {
                dailyAnswerFlow(questionID: question.id, onClose: closePartnerAnswerFlow)
            }
        }
        .zoomTransition(partnerAnswerZoomSourceID(for: question), in: zoomNamespace, enabled: !reduceMotion)
        .environment(bannerCenter)
        .paeoniaBanner(bannerCenter)
    }

    /// The daily answer flow for one question, or today's question when `questionID` is nil.
    /// It ends in the question's chat inside the same cover, so closing returns the user
    /// to the screen that opened it. Today's question opened for the first day can't be
    /// closed before it is answered.
    private func dailyAnswerFlow(questionID: UUID?, onClose: @escaping () -> Void) -> some View {
        DailyChallengeAnswerFlow(
            viewModel: dailyChallengeViewModel,
            questionID: questionID,
            requiresAnswer: questionID == nil && firstDayQuestionOpenedAt != nil,
            onClose: onClose,
            privacySafetyService: dependencies.settingsPrivacyService,
            privacyOperationProvider: dependencies.settingsPrivacyOperationProvider,
            onReportedAndLeft: actions.leftRelationship
        )
        .analyticsScreen("daily_answer")
    }

    /// The row the flow zooms out of: the locked row on the Home card when it opened from
    /// there, otherwise the question's row in the Questions tab.
    private func partnerAnswerZoomSourceID(for question: DailyChallengeQuestion) -> AnyHashable {
        partnerAnswerOpenedFromHome
            ? AnyHashable(DailyFlowZoom.homePartnerQuestion(question.id))
            : AnyHashable(question.id)
    }

    /// Keep full-screen cover insertion in the same transaction as the native zoom.
    /// Without an explicit transaction, SwiftUI can briefly draw the destination at its
    /// final full-screen size before the zoom animator takes over.
    private var zoomPresentationAnimation: Animation? {
        reduceMotion ? nil : PaeoniaMotion.heroMorph
    }

    /// Builds a streak-restore purchase view model bound to the current streak and
    /// signed-in user, for the restore sheet the streak badge opens.
    private func makeStreakRestoreViewModel() -> StreakRestoreViewModel {
        let dailyChallengeViewModel = dailyChallengeViewModel
        return StreakRestoreViewModel(
            streak: dailyChallengeViewModel.streak,
            userID: identity.currentUserID?.uuidString,
            onRestored: { [identity] count in
                // A streak bought back has its own celebration, so skip the milestones it passes.
                if let userID = identity.currentUserID {
                    StreakMilestoneStore().markRestored(upTo: count, userID: userID)
                }
                dailyChallengeViewModel.applyRestoredStreak(count)
                await dailyChallengeViewModel.refreshStreak()
            },
            // Re-read before buying, so a streak the partner already brought back
            // (or whose time ran out) is never paid for again.
            latestStreak: {
                await dailyChallengeViewModel.refreshStreak()
                return dailyChallengeViewModel.streak
            }
        )
    }

    /// Keep the daily challenge refresh visually responsive. When an answer is waiting
    /// in the outbox, flush sync first and then reload once so the revealed state lands
    /// in a single round-trip; otherwise run reload and sync concurrently.
    func refreshDailyChallenge() async {
        if !dailyChallengeViewModel.sendingAnswers.isEmpty {
            await actions.refreshDailyChallenge()
            await dailyChallengeViewModel.reload()
        } else {
            let reload = Task { await dailyChallengeViewModel.reload() }
            let sync = Task { await actions.refreshDailyChallenge() }
            await reload.value
            await sync.value
        }
    }

    /// Matches the Home card's label. "Answer to see theirs" goes straight to the
    /// Questions tab, where earlier questions wait for the user. An answered question
    /// opens its conversation, including while it waits for the partner.
    func openDailyChallengeFromHome() {
        let state = dailyChallengeViewModel.homeCardState
        if state.kind == .complete, state.completeFollowUp == .earlierQuestionsToAnswer {
            openPartnerQuestionsInQuestionsTab()
            return
        }
        if state.kind == .complete, let today = dailyChallengeViewModel.snapshot.todayQuestion {
            Task { await presentDailyChat(today, focusesNewest: false) }
            return
        }

        openAnswerFlow(source: .us)
    }

    /// Today's question is created lazily, so opening the flow before the couple has
    /// started kicks off that one-time setup; the flow shows a brief loading state until
    /// the question arrives.
    func openAnswerFlow(source: DailyFlowSource) {
        if case .loadFailed = dailyChallengeViewModel.homeCardState.kind {
            Task { await dailyChallengeViewModel.reload() }
            return
        }
        // A link to today's question keeps the first day's cover if it is up.
        if !isAnswerFlowPresented { firstDayQuestionOpenedAt = nil }
        recordTodaysQuestionOpening()
        if dailyChallengeViewModel.homeCardState.kind == .noChallenge {
            Task { await dailyChallengeViewModel.startToday() }
        }
        withAnimation(zoomPresentationAnimation) {
            dailyFlowSource = source
            dailyFlowEntrance = .zoom
            isAnswerFlowPresented = true
        }
    }

    private func openTodayAnswerIfNeeded(source: DailyFlowSource) {
        guard dailyChallengeViewModel.homeCardState.kind != .complete else { return }
        openAnswerFlow(source: source)
    }

    /// Lands on the Questions tab with the waiting questions outlined, so the user can
    /// see which rows the button meant.
    private func openPartnerQuestionsInQuestionsTab() {
        selection.wrappedValue = .questions
        focusedDailyQuestionIDs = dailyChallengeViewModel.snapshot.earlierQuestionsAwaitingAnswer.map(\.id)
    }

    func closeAnswerFlow() {
        isAnswerFlowPresented = false
    }

    func openPartnerAnswerFlow(_ question: DailyChallengeQuestion) {
        partnerAnswerOpenedFromHome = false
        withAnimation(zoomPresentationAnimation) {
            partnerAnswerQuestion = question
        }
    }

    /// A locked row on the Home card opens the same flow as the question's row.
    func openPartnerQuestionFromHome(_ id: UUID) {
        guard let question = dailyChallengeViewModel.snapshot.questions.first(where: { $0.id == id }) else { return }
        partnerAnswerOpenedFromHome = true
        withAnimation(zoomPresentationAnimation) {
            partnerAnswerQuestion = question
        }
    }

    private func closePartnerAnswerFlow() {
        partnerAnswerQuestion = nil
    }

    /// Opens a notification's destination. Every case that waits for a refresh
    /// checks afterwards that it is still the current link: `.task(id:)` cancels
    /// this handler when a newer link arrives, and the older one must neither
    /// act on stale state nor clear the newer link.
    @MainActor
    func handleDeepLink(_ deepLink: PaeoniaDeepLink?) async {
        guard let deepLink, await clearScreen(for: deepLink) else {
            return
        }

        switch deepLink {
        case .widgetDrawing, .search, .call, .topicRoundPicker, .topicRound:
            openOverCurrentScreen(deepLink)
            self.deepLink.wrappedValue = nil
        case .subscription, .dataExport, .problemReports:
            openAccountLink(deepLink)
        case .dailyReveal, .dailyChat, .dailyToday, .gameChat, .coupleChat, .topics, .topic:
            await handleQuestionsDeepLink(deepLink)
        case .memories, .memory, .memoryPhoto, .newMemory:
            await openMemories(for: deepLink)
        case .game, .gamesHub:
            await openGames(for: deepLink)
        case .streak:
            await openStreak(for: deepLink)
        case .stories, .us, .dates, .story, .firstDayAnswer, .mail, .recap:
            await openUs(for: deepLink)
        }
    }

    /// RootView opens App Store subscription management and the data download screen, then
    /// consumes the link, so acting on those here as well would race the root task. A reply to a
    /// problem report opens Report a problem in the You tab.
    private func openAccountLink(_ deepLink: PaeoniaDeepLink) {
        guard deepLink == .problemReports else { return }
        selection.wrappedValue = .settings
        models.settings(userID: identity.currentUserID).isShowingProblemReports = true
        self.deepLink.wrappedValue = nil
    }

    /// Opens Home. A link to one story also opens it in the viewer, once the stories are read.
    /// The dates timeline opens on top for a date reminder. The end of the first day
    /// sequence opens today's question in place at once, to be answered before it closes.
    /// The root keeps the first day sequence over the tabs until this link is done, so Home
    /// never shows in between, and closing the question shows the things to try on Home
    /// and ends the first day. A question answered already ends it at once.
    private func openUs(for deepLink: PaeoniaDeepLink) async {
        selection.wrappedValue = .us
        if deepLink == .dates {
            coupleDatesViewModel.requestTimeline()
        }
        if deepLink == .firstDayAnswer {
            if dailyChallengeViewModel.homeCardState.kind == .complete {
                finishFirstDay()
            } else {
                firstDayQuestionOpenedAt = dailyChallengeViewModel.sendingGeneration
                openTodaysQuestionInPlace(curtain: .glow)
            }
        }
        if case let .story(storyID, showsReplies) = deepLink {
            await storiesViewModel.reload()
            guard isCurrent(deepLink) else { return }
            storiesViewModel.requestOpen(storyID: storyID, showsReplies: showsReplies)
        }
        guard await presentUsSheet(for: deepLink, isCurrent: { isCurrent(deepLink) }) else { return }
        self.deepLink.wrappedValue = nil
    }

    /// The drawing screen, Search with the words Siri heard, or the call screen.
    private func openOverCurrentScreen(_ deepLink: PaeoniaDeepLink) {
        switch deepLink {
        case let .search(term):
            openSearch(term: term)
        case let .call(video):
            pendingCallDeepLink = CallDeepLink(video: video)
        case .topicRoundPicker, .topicRound:
            openTopicRound(deepLink)
        default:
            actions.openWidgetDrawing()
        }
    }

    /// Opens the Memories tab. A link to one memory also opens it, after reading the memories
    /// when it is not on this phone yet, on its comments or on one photo when the link asks. A
    /// memory that is gone leaves the person on the timeline. Photos Siri brought for a new
    /// memory open the new-memory form with them.
    private func openMemories(for deepLink: PaeoniaDeepLink) async {
        selection.wrappedValue = .memories
        switch deepLink {
        case let .memory(memoryID, showsComments):
            guard await showMemory(memoryID, for: deepLink, then: {
                if showsComments { memoriesViewModel.commentsRequestedMemoryID = memoryID }
            }) else { return }
        case let .memoryPhoto(memoryID, mediaAssetID):
            guard await showMemory(memoryID, for: deepLink, then: {
                memoriesViewModel.requestedPhotoID = mediaAssetID
            }) else { return }
        case let .newMemory(photoIDs):
            memoriesPath = []
            memoriesViewModel.startNewMemory(adding: MemoryPhotoInbox.take(photoIDs), for: identity.currentUserID)
        default:
            memoriesPath = []
            await memoriesViewModel.refresh()
            guard isCurrent(deepLink) else { return }
        }
        self.deepLink.wrappedValue = nil
    }

    /// Pushes the memory's screen and runs `then`, after a refresh when the memory is not on
    /// this phone yet. A memory that is gone stays closed. False when a newer link replaced
    /// this one meanwhile.
    private func showMemory(_ memoryID: UUID, for deepLink: PaeoniaDeepLink, then: () -> Void) async -> Bool {
        if memoriesViewModel.record(for: memoryID) == nil {
            await memoriesViewModel.refresh()
            guard isCurrent(deepLink) else { return false }
        }
        if memoriesViewModel.record(for: memoryID) != nil {
            memoriesPath = [MemoriesDestination(memoryID: memoryID)]
            then()
        }
        return true
    }

    private func openStreak(for deepLink: PaeoniaDeepLink) async {
        selection.wrappedValue = .us
        // The streak may have advanced, broken, or passed its restore deadline
        // since the notification was queued. Refresh before choosing the one
        // destination so a broken streak opens the purchase offer directly.
        guard await refreshStillCurrent(for: deepLink) else { return }
        openStreakDetails()
        self.deepLink.wrappedValue = nil
    }

    /// Opens a game from a notification or an invite, or the hub for `.gamesHub`, from Together on a
    /// call. Someone who has not been through the first-time steps sees them before the game. A game
    /// this build does not have opens the hub.
    private func openGames(for deepLink: PaeoniaDeepLink) async {
        selection.wrappedValue = .games
        gamesViewModel.configure(participants: gamesParticipants)
        await gamesViewModel.load()
        guard isCurrent(deepLink) else { return }
        if case let .game(kind) = deepLink, gamesViewModel.game(kind) != nil {
            gamesViewModel.open(.game(kind))
        } else if deepLink == .gamesHub {
            gamesPath = []
        }
        self.deepLink.wrappedValue = nil
    }

    /// A game card on Home, shown while the partner is in the game, or Join on the
    /// partner's avatar. Someone who has not been through the first-time steps sees
    /// them before the game.
    func openGameFromHome(_ destination: GamesDestination) {
        selection.wrappedValue = .games
        gamesViewModel.open(destination)
    }

    /// Links into the Questions tab refresh first, so a partner's answer or a
    /// new day is on screen before the question is focused or opened.
    /// A game's chat and the couple chat open at once. They need no refresh first.
    private func chatOpener(for deepLink: PaeoniaDeepLink) -> (() -> Void)? {
        switch deepLink {
        case let .gameChat(kind): { openGameChat(kind: kind) }
        case .coupleChat: { openCoupleChat() }
        default: nil
        }
    }

    private func handleQuestionsDeepLink(_ deepLink: PaeoniaDeepLink) async {
        if let openChat = chatOpener(for: deepLink) {
            openChat()
            self.deepLink.wrappedValue = nil
            return
        }
        selection.wrappedValue = .questions
        guard await refreshStillCurrent(for: deepLink) else { return }

        switch deepLink {
        case .dailyReveal(let instanceID, _):
            // The row is on the list, so a chat or topic pushed over it would hide it.
            questionsPath = []
            dailyChatQuestion = nil
            focusedDailyQuestionIDs = [instanceID]
        case .dailyChat(let questionID):
            await openDailyChat(questionID: questionID)
        case .dailyToday:
            openTodayAnswerIfNeeded(source: .questions)
        case .topics, .topic:
            openTopics(for: deepLink)
        default:
            return
        }
        guard isCurrent(deepLink) else { return }
        self.deepLink.wrappedValue = nil
    }

    /// Opens a question's chat on the Questions tab at its newest day, from a
    /// notification or the Home unread chats card. A couple has one chat per question.
    func openDailyChat(questionID: UUID) async {
        var question = await dailyChallengeViewModel.questionForChat(
            questionID: questionID, coupleID: identity.coupleID
        )
        if question == nil {
            question = await topicChatQuestion(questionID: questionID)
        }
        await presentDailyChat(question, focusesNewest: true)
    }

    /// Opens the chat of the question that one day belongs to, scrolled to that day.
    func openDailyChat(instanceID: UUID, questionID: UUID?) async {
        await presentDailyChat(
            await dailyChallengeViewModel.questionForChat(
                instanceID: instanceID, questionID: questionID, coupleID: identity.coupleID
            ),
            focusesNewest: false
        )
    }

    /// From another tab, Chats shows with the chat already open. Switching first would show
    /// the Chats list while the chat reads, then slide the chat in over it.
    private func presentDailyChat(_ question: DailyChallengeQuestion?, focusesNewest: Bool) async {
        if let question {
            await dailyChallengeViewModel.prepareChat(for: question, focusesNewest: focusesNewest)
        }
        guard !Task.isCancelled else { return }

        var transaction = Transaction()
        transaction.disablesAnimations = selection.wrappedValue != .questions
        withTransaction(transaction) {
            selection.wrappedValue = .questions
            dailyChatQuestion = question
        }
        updateDailyChatBanner(for: question)
    }

    func startOpeningDailyChat(questionID: UUID) {
        Task { await openDailyChat(questionID: questionID) }
    }

    func startOpeningDailyChat(instanceID: UUID, questionID: UUID?) {
        Task { await openDailyChat(instanceID: instanceID, questionID: questionID) }
    }

    private func refreshStillCurrent(for deepLink: PaeoniaDeepLink) async -> Bool {
        await refreshDailyChallenge()
        return isCurrent(deepLink)
    }

    func isCurrent(_ deepLink: PaeoniaDeepLink) -> Bool {
        !Task.isCancelled && self.deepLink.wrappedValue == deepLink
    }
}
