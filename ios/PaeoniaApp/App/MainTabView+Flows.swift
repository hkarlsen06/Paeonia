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
                    .onAppear { PresentingInPlace.end() }
                    .overlay {
                        if case let .inPlace(curtain?) = dailyFlowEntrance {
                            DailyFlowCurtainView(curtain: curtain)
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

    /// Runs once the cover is gone, so the notification ask can show. It waits for the
    /// Home card's seal moment to finish first. The first day's question, answered with
    /// both answers revealed, gets the first day's ending instead.
    private func offerNotificationsIfAnswered() {
        // An answer sent while this cover was up, not earlier in the app's run.
        let closesFirstDay = firstDayQuestionOpenedAt.map { $0 != dailyChallengeViewModel.sendingGeneration } ?? false
        if firstDayQuestionOpenedAt != nil {
            actions.firstDayQuestionClosed()
        }
        firstDayQuestionOpenedAt = nil
        guard dailyChallengeViewModel.hasSentAnswer else { return }
        let awaitsPartner = dailyChallengeViewModel.takeAnswerAwaitingPartner()
        // On Chats the card folds away into the list, so nothing on screen says the answer went in.
        if awaitsPartner, selection.wrappedValue == .questions,
           !dailyChallengeViewModel.homeCardState.hasPartnerAnsweredToday {
            let partnerName = dailyChallengeViewModel.participants.partnerName
            bannerCenter.show(.info(
                message: String(localized: .dailyChallengeAnsweredWaitingToast(partnerName)),
                systemImage: "checkmark.circle"
            ))
        }
        let answeredTogether = closesFirstDay && !awaitsPartner
            && dailyChallengeViewModel.homeCardState.hasPartnerAnsweredToday
        Task {
            try? await Task.sleep(for: DailyPromptCard.momentLength)
            if answeredTogether {
                actions.answeredFirstQuestionTogether()
            } else {
                actions.sentSomethingToPartner(.answer(awaitsPartner: awaitsPartner))
            }
        }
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

    /// The milestone moment sheet, and the check that opens it.
    private func presentingStreakMilestones(on content: some View) -> some View {
        content
            .sheet(item: $streakMilestone) { moment in
                StreakMilestoneView(days: moment.days, isSave: moment.isSave, onClose: { streakMilestone = nil })
                    .analyticsScreen("streak_milestone")
                    .presentationDetents([.large])
                    .presentationBackground(.paeoniaSurfacePrimary)
            }
            // Checks again whenever the count changes and whenever the screen is free,
            // so a milestone reached while another sheet was open still shows after it.
            .onChange(of: streakMilestoneCheck, initial: true) {
                celebrateStreakMilestoneIfDue()
            }
    }

    private var streakMilestoneStore: StreakMilestoneStore { StreakMilestoneStore() }

    private var streakMilestoneCheck: StreakMilestoneCheck {
        StreakMilestoneCheck(
            count: dailyChallengeViewModel.streak.currentCount,
            savedOn: dailyChallengeViewModel.streak.savedOn,
            userID: identity.currentUserID,
            isScreenBusy: scenePhase != .active
                || !launchIntroComplete
                || isModalOpen
        )
    }

    /// Shows the moment a free save brought the streak back, or the milestone moment
    /// when the streak reaches a milestone, if this phone has not celebrated it. Waits
    /// while the app is in the background, the launch intro is playing, or another flow
    /// or sheet is open. The answer flow claims both itself on its completion screen.
    private func celebrateStreakMilestoneIfDue() {
        let check = streakMilestoneCheck
        let streak = dailyChallengeViewModel.streak
        guard !check.isScreenBusy, !streak.isRestorable else { return }
        if let saveDay = streak.freshSaveDay, claimStreakSave(saveDay, streak.currentCount) {
            streakMilestone = StreakMilestoneMoment(days: streak.currentCount, isSave: true)
            return
        }
        guard let days = claimStreakMilestone(check.count) else { return }
        streakMilestone = StreakMilestoneMoment(days: days)
    }

    private func claimStreakMilestone(_ count: Int) -> Int? {
        guard let userID = identity.currentUserID else { return nil }
        return streakMilestoneStore.claim(count: count, userID: userID)
    }

    /// Claims the moment for the free save made on `day`, which brought the streak to `count`.
    private func claimStreakSave(_ day: String, _ count: Int) -> Bool {
        guard let userID = identity.currentUserID else { return false }
        return streakMilestoneStore.claimSave(on: day, count: count, userID: userID)
    }

    /// Keep full-screen cover insertion in the same transaction as the native zoom.
    /// Without an explicit transaction, SwiftUI can briefly draw the destination at its
    /// final full-screen size before the zoom animator takes over.
    private var zoomPresentationAnimation: Animation? {
        reduceMotion ? nil : PaeoniaMotion.heroMorph
    }

    /// Tapping the streak badge. A broken streak that can still be bought back opens
    /// the restore offer; an intact streak opens the read-only detail sheet.
    func openStreakDetails() {
        switch dailyChallengeViewModel.streak.entryDestination {
        case .restore:
            showStreakRestore = true
        case .detail:
            showStreakDetail = true
        case .milestone(let days):
            streakMilestone = StreakMilestoneMoment(days: days)
        }
    }

    /// Builds a streak-restore purchase view model bound to the current streak and
    /// signed-in user. Shared by the badge-opened restore sheet and the answer flow's
    /// completion screen, so a restore refreshes the streak whichever path bought it.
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

    /// Keep the daily challenge refresh visually responsive. Read the challenge first
    /// so partner answers and day rollover appear without waiting for broader app sync,
    /// then sync and read once more in case that sync flushed a queued local answer.
    func refreshDailyChallenge() async {
        await dailyChallengeViewModel.reload()
        await actions.refreshDailyChallenge()
        await dailyChallengeViewModel.reload()
    }

    /// Matches the Home card's label. "See partner's answers" goes straight to the
    /// Questions tab, where earlier questions wait for the user. An answered question
    /// opens its conversation, including while it waits for the partner.
    func openDailyChallengeFromHome() {
        let state = dailyChallengeViewModel.homeCardState
        if state.kind == .complete, state.hasEarlierQuestionsToAnswer {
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
        // A link to today's question keeps the first day's cover if it is up.
        if !isAnswerFlowPresented {
            firstDayQuestionOpenedAt = nil
        }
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
        case .subscription, .dataExport:
            // RootView owns these: it opens App Store subscription management or the
            // data download screen, then consumes the link. Acting here as well would
            // race the root task.
            break
        case .dailyReveal, .dailyChat, .dailyToday, .gameChat, .coupleChat, .topics, .topic:
            await handleQuestionsDeepLink(deepLink)
        case .memories, .memory, .memoryPhoto, .newMemory:
            await openMemories(for: deepLink)
        case .game, .gamesHub:
            await openGames(for: deepLink)
        case .streak:
            await openStreak(for: deepLink)
        case .stories, .us, .dates, .story, .firstDayAnswer, .mail, .recap, .widgetPhoto:
            await openUs(for: deepLink)
        }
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
        if deepLink == .widgetPhoto {
            // Both screens push on the Us tab, so the drawing makes way for the photo.
            widgetDrawingPresented.wrappedValue = false
            isWidgetPhotoPresented = true
        }
        if deepLink == .firstDayAnswer {
            if dailyChallengeViewModel.homeCardState.kind == .complete {
                actions.firstDayQuestionClosed()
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
            memoriesPath = [memoryID]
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
        var question = await dailyChallengeViewModel.questionForChat(questionID: questionID)
        if question == nil {
            question = await topicChatQuestion(questionID: questionID)
        }
        await presentDailyChat(question, focusesNewest: true)
    }

    /// Opens the chat of the question that one day belongs to, scrolled to that day.
    func openDailyChat(instanceID: UUID) async {
        await presentDailyChat(
            await dailyChallengeViewModel.questionForChat(instanceID: instanceID),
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
        if question == nil {
            bannerCenter.show(
                .error(
                    title: String(localized: .dailyChatErrorUnavailableTitle),
                    message: String(localized: .dailyChatErrorUnavailableMessage)
                )
            )
        }
    }

    func startOpeningDailyChat(questionID: UUID) {
        Task { await openDailyChat(questionID: questionID) }
    }

    func startOpeningDailyChat(instanceID: UUID) {
        Task { await openDailyChat(instanceID: instanceID) }
    }

    private func refreshStillCurrent(for deepLink: PaeoniaDeepLink) async -> Bool {
        await refreshDailyChallenge()
        return isCurrent(deepLink)
    }

    func isCurrent(_ deepLink: PaeoniaDeepLink) -> Bool {
        !Task.isCancelled && self.deepLink.wrappedValue == deepLink
    }
}
