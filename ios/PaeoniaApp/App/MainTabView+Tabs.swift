import Foundation
import SwiftUI
import UIKit

/// The tabs and the views they show.
extension MainTabView {
    /// Declared above the Games stack, before it appears. Only Games gets it there: above
    /// a stack it overrides every screen in it, so another tab's chat couldn't hide the bar.
    private var gameTabBarVisibility: Visibility {
        hidesTabBarForGame ? .hidden : .automatic
    }

    /// A game is on its way to the front of Games, or is there. Chats hides its bar for it
    /// too, through the switch: its `.visible` there would win over the game's `.hidden`.
    var hidesTabBarForGame: Bool {
        (gameChatReturn.isPending || selection.wrappedValue == .games && !gamesPath.isEmpty)
            && hidesTabBarInGames
    }

    /// A bar along the top leaves a game its space. A bottom or side bar takes it.
    private var hidesTabBarInGames: Bool {
        tabBarPlacement != .topBar
    }

    func selectTab(_ tab: MainTab) {
        if tab == .games, selection.wrappedValue == .questions, !gamesPath.isEmpty, hidesTabBarInGames {
            guard !gameChatReturn.isPending else { return }
            var transaction = Transaction(animation: nil)
            transaction.disablesAnimations = true
            withTransaction(transaction) {
                gameChatReturn.isPending = true
                gameChatReturn.layout.waitsForKeyboard = gameChatReturn.layout.isKeyboardDocked
                gameChatReturn.layout.layoutReadyFrame = nil
            }
            PaeoniaKeyboard.dismiss()
            return
        }
        gameChatReturn.isPending = false
        gameChatReturn.layout.layoutReadyFrame = nil
        // A chat waiting for Games to show its game no longer opens.
        if tab != .games { pendingGameChatSheet = nil }
        PaeoniaKeyboard.dismiss()
        guard !gamesPath.isEmpty, selection.wrappedValue == .games || tab == .games else {
            selection.wrappedValue = tab
            return
        }
        var transaction = Transaction(animation: nil)
        transaction.disablesAnimations = true
        withTransaction(transaction) { selection.wrappedValue = tab }
    }

    @ViewBuilder
    func content(for tab: MainTab) -> some View {
        switch tab {
        case .us:
            MainTabUsRoot(root: self)
        case .questions:
            MainTabQuestionsRoot(root: self)
        case .camera:
            cameraTab
        case .games:
            MainTabGamesRoot(root: self)
        case .memories:
            MainTabMemoriesRoot(root: self)
        }
    }

    var mailViewModel: MailViewModel { models.mail }

    func badgeCount(for tab: MainTab) -> Int {
        switch tab {
        // The server's counts, the same ones the app icon adds up. Questions includes
        // the unread memory and story chats, since its list shows them. Home counts
        // the stories and letters from this phone's own lists, so opening one clears it at once.
        case .questions: AppBadges.shared.counts.questions
        case .games: AppBadges.shared.counts.games
        case .us:
            StoryTimeline.unseenCount(storiesViewModel.stories, partner: identity.partnerUserID, at: storyBadgeDate)
                + mailViewModel.waiting.count
                // Shown on the You button too, whose page is on this tab.
                + AppBadges.shared.counts.more
        case .camera, .memories: 0
        }
    }

    var gamesTab: some View {
        clearingGamesBadge(
            on: GamesRootView(viewModel: gamesViewModel, path: $gamesPath, tabBarVisibility: gameTabBarVisibility)
                .gameChatPanel(
                    $gameChatSheet,
                    openGame: openGameKind,
                    partnerOpened: presenceModel.partnerOpenedGameChat,
                    partnerPeeks: gameChatPartnerPeekIsWelcome
                )
                .environment(\.gameChatIsOpen, gameChatIsOpen)
        )
    }

    var gamesParticipants: GameParticipants {
        GameParticipants(
            currentUserID: identity.currentUserID,
            coupleID: identity.coupleID,
            partnerName: dailyChallengeParticipants.partnerName,
            currentName: identity.currentDisplayName ?? String(localized: .dailyChallengeChoiceYou),
            currentPhotoAssetID: identity.currentProfilePhotoAssetID,
            partnerPhotoAssetID: identity.partnerProfilePhotoAssetID,
            currentSharedName: identity.currentDisplayName,
            partnerSharedName: identity.partnerName?.sharedName
        )
    }

    var storyPeople: StoryPeople {
        StoryPeople(
            currentUserID: identity.currentUserID,
            currentName: identity.currentDisplayName?.trimmedNonEmpty ?? String(localized: .pairingCelebrationYouName),
            currentPhotoAssetID: identity.currentProfilePhotoAssetID,
            partnerUserID: identity.partnerUserID,
            partnerName: dailyChallengeParticipants.partnerName,
            partnerPhotoAssetID: identity.partnerProfilePhotoAssetID
        )
    }

    var memoriesTab: some View {
        NavigationStack(path: $memoriesPath) {
            MemoriesScreen(
                currentUserID: identity.currentUserID,
                viewModel: memoriesViewModel,
                stories: storiesViewModel,
                storyPeople: storyPeople,
                gameRounds: gamesViewModel.guessMySpot.history,
                openSavedMemory: openSavedMemory
            )
            .searchToolbarButton(action: openSearch)
            .analyticsScreen("memories")
        }
    }

    var usTab: some View {
        @Bindable var youPage = models.youPage
        return NavigationStack {
            // On iPhone, Home leaves its navigation bar empty and draws its own header
            // (`emptyNavigationBar`). Screens pushed from it fill the bar.
            pushingUsChat(on: withRecap(pairedHome))
                // Shows only where Home's navigation bar has buttons, on a wide iPad.
                .searchToolbarButton(placement: .topBarTrailing, needsWidth: true, action: openSearch)
                .analyticsScreen("us")
                .navigationBarTitleDisplayMode(.inline)
                .navigationDestination(isPresented: widgetDrawingPresented) {
                    widgetDrawingScreen
                }
                .navigationDestination(isPresented: $youPage.isOpen) { youScreen }
                .lookBackDrawingHistory(
                    isPresented: $isLookBackDrawingHistoryPresented,
                    revisionID: lookBackDrawingRevisionID, dependencies: dependencies
                )
                .mailSheet(mailViewModel, people: MailPeople(
                    currentUserID: identity.currentUserID,
                    partnerUserID: identity.partnerUserID,
                    partnerName: dailyChallengeParticipants.partnerName,
                    onReportedAndLeft: actions.leftRelationship
                ))
                .onChange(of: widgetDrawingPresented.wrappedValue) { _, isPresented in
                    if isPresented {
                        didSendWidgetDrawing = false
                        // The widget's link can come while a chat or the You page is open here.
                        usChat.question = nil
                        models.youPage.isOpen = false
                    } else if didSendWidgetDrawing {
                        didSendWidgetDrawing = false
                        offerPrimers(after: .drawing)
                    }
                }
        }
    }

    private var widgetDrawingScreen: some View {
        WidgetDrawingView(
            ownerUserID: identity.currentUserID,
            coupleID: identity.coupleID,
            authorName: identity.currentDisplayName,
            partnerDisplayName: dailyChallengeParticipants.partnerName,
            viewModel: dependencies.widgetDrawingViewModel,
            historyViewModel: dependencies.widgetHistoryViewModel,
            historyThumbnailLoader: dependencies.widgetHistoryThumbnailLoader,
            onSentDrawing: {
                didSendWidgetDrawing = true
                firstStepsModel.clearGiftReminder(sentDrawing: true)
            }
        )
        .analyticsScreen("widget_drawing")
    }

    private var pairedHome: some View {
        PairedHomeView(
            currentUserID: identity.currentUserID,
            coupleID: identity.coupleID,
            currentDisplayName: identity.currentDisplayName,
            currentProfilePhotoAssetID: identity.currentProfilePhotoAssetID,
            partner: identity.partnerName,
            partnerProfilePhotoAssetID: identity.partnerProfilePhotoAssetID,
            accessNotice: identity.accessNotice,
            relationshipStartedOn: milestoneViewModel.startedOn,
            milestoneIsSaving: milestoneViewModel.isSaving,
            milestoneIsLoading: !milestoneViewModel.isPresentationReady || !coupleDatesViewModel.hasLoaded,
            onSaveRelationshipStartedOn: { date in
                await milestoneViewModel.save(startedOn: date)
            },
            coupleDates: coupleDatesViewModel,
            coupleDateNames: CoupleDateNames(
                currentUserID: identity.currentUserID,
                partnerUserID: identity.partnerUserID,
                partnerName: dailyChallengeParticipants.partnerName
            ),
            dailyChallengeCardState: dailyChallengeViewModel.homeCardState,
            dailyChallengeStreak: dailyChallengeViewModel.streakPill,
            zoomNamespace: zoomNamespace,
            locationMapState: locationMapState,
            mapTiles: models.mapTiles,
            onPromptCurrentLocation: {
                Task { await actions.shareLocation() }
            },
            onPauseLocationSharing: { end in
                Task { await locationViewModel.pauseSharing(until: end) }
            },
            // Topic chats stay off Home. The Topics card says when one has a new message.
            unreadChats: dailyChallengeViewModel.unreadChatsOnHome.map { summary in
                UnreadChatRow(
                    id: summary.subject.id,
                    prompt: dailyChallengeViewModel.questionPrompt(for: summary.subject.id),
                    preview: summary.lastMessagePreview
                )
            },
            onOpenChat: openChatOverUs(questionID:),
            games: gamesViewModel,
            hearts: heartsViewModel,
            onOpenGame: openGameFromHome,
            onTapStreak: openStreakDetails,
            onOpenJustUs: showCoupleChat,
            onOpenDailyChallenge: openDailyChallengeFromHome,
            onOpenPartnerQuestion: openPartnerQuestionFromHome,
            firstSteps: firstSteps,
            onOpenFirstStep: openFirstStep,
            onCloseFirstSteps: closeFirstSteps,
            onNamePartnerInNotifications: namePartnerInNotifications,
            onOpenWidgetDrawing: actions.openWidgetDrawing,
            lookBack: lookBackViewModel,
            onOpenLookBack: openLookBack,
            stories: storiesViewModel,
            storyPeople: storyPeople,
            mail: mailViewModel,
            memories: memoriesViewModel,
            onRefresh: {
                await refreshDailyChallenge()
                await actions.refreshHome()
            }
        )
        .onOpenSavedMemory(openSavedVisitMemory)
        .environment(models.youPage)
        .environment(\.nearbyVisitExpiry, locationViewModel.nearbyVisitExpiry(
            userID: identity.currentUserID, coupleID: identity.coupleID, partnerID: identity.partnerUserID
        ))
        .environment(\.deferredGift, deferredGift)
    }

    private var deferredGift: HomeDeferredGift? {
        guard let revisionID = firstStepsModel.deferredGiftRevisionID else { return nil }
        return HomeDeferredGift(
            review: {
                lookBackDrawingRevisionID = revisionID
                isLookBackDrawingHistoryPresented = true
            },
            dismiss: { firstStepsModel.clearGiftReminder(sentDrawing: false) }
        )
    }

    var questionsTab: some View {
        NavigationStack(path: $questionsPath) {
            questionsContent
                .searchToolbarButton(action: openSearch)
                .analyticsScreen("questions")
                .navigationDestination(for: QuestionsDestination.self, destination: questionsDestination)
                .navigationDestination(item: $gameChatDestination) { destination in
                    ThreadChatScreen(viewModel: destination.viewModel)
                        .id(destination.id)
                }
        }
        .sheet(item: $privateTopicAwaitingConsent) { privateTopicConsentSheet(for: $0) }
        .onChange(of: topicsViewModel.hasPrivateTopicsConsent) {
            closePrivateTopicsWithoutConsent()
        }
        .onChange(of: questionsPath) { restoreTabBarAfterTopicChat() }
    }

    private var questionsContent: some View {
        DailyChallengeScreen(
            viewModel: dailyChallengeViewModel,
            zoomNamespace: zoomNamespace,
            focusedQuestionIDs: $focusedDailyQuestionIDs,
            chatQuestion: $dailyChatQuestion,
            requestedConversationID: $requestedConversationID,
            isCoupleChatRequested: $isCoupleChatRequested,
            onOpenAnswerFlow: { openAnswerFlow(source: .questions) },
            onTapStreak: openStreakDetails,
            onRefresh: {
                await refreshDailyChallenge()
            },
            onAnswerPartnerQuestion: openPartnerAnswerFlow,
            privacySafetyService: dependencies.settingsPrivacyService,
            privacyOperationProvider: dependencies.settingsPrivacyOperationProvider,
            onReportedAndLeft: actions.leftRelationship,
            conversations: chatSummaries.conversations(
                memories: memoriesViewModel.timeline.flatMap(\.memories),
                stories: storiesViewModel.stories
            ),
            storyPeople: storyPeople,
            stories: storiesViewModel,
            topicsCard: questionsTopicsCard,
            coupleID: identity.coupleID,
            partnerGameKinds: Set(gamesViewModel.partnerGameKinds),
            hidesTabBarForGame: hidesTabBarForGame
        )
    }

    /// The Topics card on the Questions tab, and the topic questions that join its list.
    private var questionsTopicsCard: TopicsCardContent {
        TopicsCardContent(
            topics: topicsViewModel.cardTopics,
            hook: topicsHook,
            isShown: !topicsViewModel.hasLoadedOverview || !topicsViewModel.overview.isEmpty,
            onOpen: openTopics,
            waitingQuestions: topicsViewModel.waitingQuestions,
            topicTitles: topicsViewModel.titlesByKey
        )
    }

    private var youScreen: some View {
        settingsView
            .searchToolbarButton(action: openSearch)
            .toolbar {
                PaeoniaToolbarMark()
                PresenceToolbarItem()
            }
            .analyticsScreen("settings")
            // Privacy and safety has the switch for private topics.
            .environment(topicsViewModel)
            .environment(models.youPage)
    }

    private var settingsView: some View {
        SettingsView(
            viewModel: models.settings(userID: identity.currentUserID),
            currentUserID: identity.currentUserID,
            currentDisplayName: identity.currentDisplayName,
            currentCustomProfilePhotoAssetID: identity.currentCustomProfilePhotoAssetID,
            currentProviderProfilePhotoAssetID: identity.currentProviderProfilePhotoAssetID,
            partnerUserID: identity.partnerUserID,
            partner: identity.partnerName,
            partnerProfilePhotoAssetID: identity.partnerProfilePhotoAssetID,
            relationshipStartedOn: milestoneViewModel.startedOn,
            milestoneIsSaving: milestoneViewModel.isSaving,
            onSaveRelationshipStartedOn: { date in
                await milestoneViewModel.save(startedOn: date)
            },
            coupleDates: coupleDatesViewModel,
            locationViewModel: locationViewModel,
            partnerName: dailyChallengeParticipants.partnerName,
            ownAccess: identity.ownAccess,
            onLeftRelationship: actions.leftRelationship,
            onLogout: actions.logOut,
            onDeleteAccount: actions.deleteAccount,
            isLoggingOut: actions.isLoggingOut,
            onUpdateProfile: { [updateProfile = actions.updateProfile] displayName, photoUpdate in
                await updateProfile(displayName, photoUpdate)
            },
            onPurchasesRestored: { [purchasesRestored = actions.purchasesRestored] in
                await purchasesRestored()
            },
            markRow: SettingsMarkRow(
                mark: gamesViewModel.ownMark.mark(of: identity.currentUserID),
                loadEditor: { [gamesViewModel] in await gamesViewModel.makeMarkEditor() }
            ),
            editors: settingsEditors,
            problemReports: models.problemReports.report(userID: identity.currentUserID, coupleID: identity.coupleID),
            privacySafetyService: dependencies.settingsPrivacyService,
            privacyOperationProvider: dependencies.settingsPrivacyOperationProvider
        )
    }
}

/// What the Us tab badge counts from. A change restarts `MainTabStoryBadgeObserver`'s task.
struct StoryBadgeKey: Equatable {
    let stories: [Story]
    let partner: UUID?
}

/// Separate `View` boundaries for each tab so `@Observable` reads inside one tab
/// register on that tab's AttributeGraph node instead of invalidating `MainTabView.body`
/// and its sibling tabs.
private struct MainTabUsRoot: View {
    let root: MainTabView
    var body: some View { root.usTab }
}

private struct MainTabQuestionsRoot: View {
    let root: MainTabView
    var body: some View { root.questionsTab }
}

private struct MainTabGamesRoot: View {
    let root: MainTabView
    var body: some View { root.gamesTab }
}

private struct MainTabMemoriesRoot: View {
    let root: MainTabView
    var body: some View { root.memoriesTab }
}
