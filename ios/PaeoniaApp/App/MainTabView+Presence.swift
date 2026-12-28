import SwiftUI

/// The identity of the task that runs the presence model. A new couple, or the app coming back to
/// the foreground, starts it again. A call keeps it running in the background.
struct PresenceRunKey: Hashable {
    var coupleID: UUID?
    var follows: Bool
}

/// The partner's avatar over every screen (`Features/Presence`).
extension MainTabView {
    var presenceModel: PartnerPresenceModel { models.presence }

    /// The tabs with "Just us" that pulls in from the right edge, under the call overlay. The overlay
    /// is outside "Just us", so its composer keeps the avatar and the bubble clear, and its call
    /// button has the starter.
    var tabsUnderOverlays: some View {
        tabNavigation
            .coupleChatSlideOver(
                isPresented: $isCoupleChatSlidOver, isEnabled: allowsCoupleChatSwipe, peeks: coupleChatPeekIsWelcome,
                partnerOpened: presenceModel.partnerOpenedCoupleChat, partnerPeeks: coupleChatPartnerPeekIsWelcome
            )
            .modifier(CallPhotoKeeping(userID: identity.currentUserID, memories: memoriesViewModel))
            .modifier(CallTogetherSharing(
                openTopic: openTopicKey, openMemory: memoriesPath.last?.memoryID,
                savedMemory: cameraTabModel.path.last?.memoryID, topics: topicsViewModel,
                rounds: models.topicRounds, presence: presenceModel))
    }

    /// The topic on screen in the Questions tab, if one is.
    private var openTopicKey: String? {
        if case let .topic(key) = questionsPath.last { key } else { nil }
    }

    /// Runs the presence model while the app is in front or a call runs, keeps it told what is on
    /// screen, and opens what the avatar asks for. The model is in the environment for Settings.
    /// High-churn `@Observable` observers live in `MainTabPresenceObserver` so status/presence/chat
    /// ticks never invalidate `MainTabView.body` or the tab subtrees.
    func runningPresence(on content: some View) -> some View {
        showingPartner(on: content)
            .environment(presenceModel)
            // The partner's battery and weather on the Us tab, and "Share my battery" in Settings.
            .environment(models.partnerStatus)
            // Decides on the Us tab whether the partner's time zone may be remembered.
            .environment(\.partnerSharesLocation, locationViewModel.partnerSharesLocation)
            .background {
                MainTabPresenceObserver(
                    coupleID: identity.coupleID,
                    isHere: isHere,
                    hasLaunched: tabsRevealed && launchLinkOpened,
                    viewer: presenceViewer,
                    visibleChatSubject: visibleChatSubject,
                    startedAt: messageNoticeStartedAt,
                    presenceModel: presenceModel,
                    partnerSeesYou: models.partnerSeesYou,
                    usVisit: usVisit,
                    isUsCovered: isUsCovered,
                    partnerStatus: models.partnerStatus,
                    chatSummaries: chatSummaries,
                    gamesViewModel: gamesViewModel,
                    locationViewModel: locationViewModel,
                    topicsViewModel: topicsViewModel,
                    onOpenPresenceRequest: openPresenceRequest,
                    showGameBanner: showGameBanner,
                    showSharingBanner: showSharingBanner
                )
            }
    }

    private func showingPartner(on content: some View) -> some View {
        presentingPartnerStatus(on: content)
            // Sheets and full-screen flows need the same placement and call actions as the tabs.
            .callOverlay(
                participants: dailyChallengeParticipants, presence: presenceModel, coupleID: identity.coupleID,
                deepLink: $pendingCallDeepLink)
    }

    /// The full reading, opened from the info button on the floating avatar's status panel.
    private func presentingPartnerStatus(on content: some View) -> some View {
        content.sheet(isPresented: $isPartnerStatusPresented) {
            PartnerStatusSheet(
                status: models.partnerStatus, partnerName: dailyChallengeParticipants.partnerName,
                locationCapturedAt: locationMapState.partnerCapturedAt)
        }
    }

    /// A short trip to Control Center or a system alert keeps this person here. Leaving for the
    /// background takes them out of the room, and the partner sees them go.
    private var isHere: Bool {
        scenePhase != .background
    }

    /// Where this person is, as the partner's pill names it: a live round, the chat on screen,
    /// today's question, the drawing, the game, topic or memory pushed on its tab, or else the tab. Any other
    /// sheet or cover counts as the tab under it, so a letter being written or a story being made stays
    /// a surprise. The round's cover sits over every tab and chat, and the picker and the consent
    /// sheet stay the tab.
    private var presencePlace: AppPlace {
        if let round = models.topicRounds.round { return .round(round) }
        if let visibleChatSubject { return .chat(visibleChatSubject) }
        if isAnswerFlowPresented { return .todaysQuestion }
        let tab = selection.wrappedValue
        switch tab {
        case .us where widgetDrawingPresented.wrappedValue:
            return .drawing
        case .us where models.youPage.isOpen:
            return .tab(.you)
        case .games:
            if let openGameKind { return .game(openGameKind) }
        case .questions:
            if case let .topic(key) = questionsPath.last { return .topic(key) }
        case .memories:
            if let memoryID = memoriesPath.last?.memoryID { return .memory(memoryID) }
        case .camera:
            if let memoryID = cameraTabModel.path.last?.memoryID { return .memory(memoryID) }
        case .us:
            break
        }
        // The camera counts as the tab this person came from.
        return .tab(TabPlace(tab) ?? TabPlace(cameraTabModel.previousTab) ?? .us)
    }

    /// This person's visit to Us, for the line that says the partner sees them too.
    private var usVisit: PartnerSeesYouLine.Visit {
        guard selection.wrappedValue == .us, scenePhase == .active, !AppLockModel.shared.isCovering else {
            return .away
        }
        // The celebration opens into Us, and the first day ends there.
        if isFrontTabCovered || usArrival?.isActive == true || firstStepsLanding?.isPending == true
            || deepLink.wrappedValue == .firstDayAnswer {
            return .covered
        }
        return hasArrived && launchLinkOpened ? .clear : .arriving
    }

    /// What `usVisit` leaves out: a sheet or screen that a card on Us opened, a banner, the chat's edge
    /// peeking in and a first flower still to come.
    private func isUsCovered() -> Bool {
        PaeoniaAppWindow.isCovered || PartnerOverlayCovers.pushedNavigation != nil || bannerCenter.content != nil
            || awaitsFirstFlower || SwipeLessons[.justUs].isPeeking(at: .now)
    }

    /// What this person has on screen, so the avatar leaves out the chat and the place they are in.
    private var presenceViewer: PresenceViewerPlace {
        let openGame = openGameKind
        return PresenceViewerPlace(
            place: presencePlace,
            visibleChat: visibleChatSubject,
            gameChat: identity.coupleID.flatMap { coupleID in
                openGame.map { GameChatSubject(coupleID: coupleID, kind: $0) }
            },
            // Open on the Us tab whichever tab shows, so a trip to another tab doesn't tell the
            // partner again that this person opened it.
            isDrawing: widgetDrawingPresented.wrappedValue
        )
    }

    /// A game that newly needs this person, in the avatar's words, while the avatar can't say it.
    private func showGameBanner(_ kind: GameKind, _ need: GameNeed) {
        let callout = PresenceCallout.game(kind, need)
        guard let detail = callout.detail(partnerName: dailyChallengeParticipants.partnerName) else { return }
        bannerCenter.showNews(.info(
            title: callout.title(partnerName: dailyChallengeParticipants.partnerName), message: detail, gameKind: kind,
            action: { PaeoniaNotificationRouter.shared.route(.game(kind)) }
        ))
    }

    /// The partner turned location sharing on, in the avatar's words, while the avatar can't say it.
    private func showSharingBanner() {
        bannerCenter.showNews(.info(
            title: dailyChallengeParticipants.partnerName,
            message: String(localized: .presenceStatusStartedSharingLocation),
            imageData: PaeoniaAppGroup.partnerAvatarData(),
            action: { PaeoniaNotificationRouter.shared.route(.us) }
        ))
    }

    /// Opens what a tap on the partner's avatar asked for. The avatar has closed the sheets and
    /// covers over the tabs first.
    private func openPresenceRequest() {
        switch presenceModel.takeOpenRequest() {
        case let .place(place):
            open(place)
        case let .link(link):
            isCoupleChatSlidOver = false
            PaeoniaNotificationRouter.shared.route(link)
        case .partnerStatus:
            isPartnerStatusPresented = true
        case .presenceSetting:
            openPresenceSetting()
        case nil:
            break
        }
    }

    private func openPresenceSetting() {
        isCoupleChatSlidOver = false
        models.settings(userID: identity.currentUserID).isShowingPresence = true
        let wasOpen = models.youPage.isOpen
        openYou()
        // A screen left open over the You page covers the menu, which hears of this only once it shows.
        guard wasOpen else { return }
        Task {
            await FirstStepsLanding.nextLayout()
            guard selection.wrappedValue == .us, models.youPage.isOpen,
                  let navigation = PartnerOverlayCovers.pushedNavigation, navigation.viewControllers.count > 2
            else { return }
            navigation.popToViewController(navigation.viewControllers[1], animated: false)
        }
    }

    /// The You page is on Us, which shows one pushed screen at a time.
    func openYou() {
        widgetDrawingPresented.wrappedValue = false
        usChat.question = nil
        selection.wrappedValue = .us
        models.youPage.isOpen = true
    }

    /// Goes where the partner is. A tab opens at its first screen. The call overlay opens the call.
    private func open(_ place: AppPlace) {
        if case let .chat(subject) = place {
            openChatAction(for: subject)()
            return
        }
        isCoupleChatSlidOver = false
        dismissGameChatSheet()
        switch place {
        case let .game(kind):
            openGameFromHome(.game(kind))
        case .drawing:
            actions.openWidgetDrawing()
        case let .topic(key):
            PaeoniaNotificationRouter.shared.route(.topic(key: key))
        case let .memory(id):
            PaeoniaNotificationRouter.shared.route(.memory(memoryID: id, showsComments: false))
        case let .round(round):
            models.topicRounds.open(round)
        case .todaysQuestion:
            PaeoniaNotificationRouter.shared.route(.dailyToday(coupleDayID: nil))
        case .tab(.you):
            openYou()
        case let .tab(place):
            guard let tab = place.mainTab else { break }
            switch tab {
            case .us:
                models.youPage.isOpen = false
                widgetDrawingPresented.wrappedValue = false
                usChat.question = nil
            case .questions: questionsPath = []
            case .games: gamesPath = []
            case .memories: memoriesPath = []
            case .camera: break
            }
            selection.wrappedValue = tab
        case .chat, .call:
            break
        }
    }
}

/// Tells the partner during a call which topic, memory or live round question this person opens, and
/// says on the call what the partner opened from Together (`CallTogether`), which stays until it is
/// dealt with (`PartnerPresenceModel.callTogether`). The call's window has no
/// app environment, so the app says it as the topic, the memory or the round's question opens. Today's
/// question says it from the Together sheet. A private topic is never named outside it, so its callout
/// says only that a topic opened or started. An open round screen moves to the partner's round
/// question without a callout. The partner's news comes from the call and not from a view's change,
/// so it arrives with the app in the background too, for Picture in Picture.
struct CallTogetherSharing: ViewModifier {
    let openTopic: String?
    let openMemory: UUID?
    /// Open on the camera it came from.
    let savedMemory: UUID?
    let topics: TopicsViewModel
    let rounds: TopicRoundCoordinator
    let presence: PartnerPresenceModel

    @Environment(CallCenter.self) private var callCenter: CallCenter?

    func body(content: Content) -> some View {
        content
            .onChange(of: openTopic) { _, key in
                if let key { callCenter?.engine.shareTogether(.topic(key: key)) }
            }
            .onChange(of: openMemory) { _, id in
                if let id { callCenter?.engine.shareTogether(.memory(id: id)) }
            }
            .onChange(of: savedMemory) { _, id in
                if let id { callCenter?.engine.shareTogether(.memory(id: id)) }
            }
            .onChange(of: rounds.round) { _, round in
                if let round { callCenter?.engine.shareTogether(.round(round)) }
            }
            .task { await followPartnerTogether() }
    }

    private func followPartnerTogether() async {
        guard let callCenter else { return }
        var last = callCenter.session?.partnerTogether
        for await news in Observations({ callCenter.session?.partnerTogether }) where news != last {
            last = news
            guard let news else { continue }
            if case let .round(round) = news.together, rounds.follow(round) { continue }
            let isShown = presence.partnerOpenedTogether(notice(for: news.together))
            if isShown, case .round = news.together { cueRoundInvite() }
        }
    }

    /// A round invite asks the person to join, so unlike the other things the partner opens it makes a
    /// sound and a tap. Sleep mode keeps it quiet, as it does for hearts. Haptics can't play in the
    /// background, where Picture in Picture shows the invite, so there only the sound plays.
    private func cueRoundInvite() {
        guard callCenter?.session?.sleep.isAsleepHere != true else { return }
        GameSound.nudge.play(in: .app)
        if UIApplication.shared.applicationState == .active { PaeoniaHaptics.partnerInvited() }
    }

    private func notice(for together: CallTogether) -> CallTogetherNotice {
        let key: String? = switch together {
        case let .topic(key): key
        case let .round(round): round.topicKey
        case .question, .memory, .drawing, .games: nil
        }
        guard let key, let topic = topics.topic(key) else {
            return CallTogetherNotice(together: together)
        }
        return CallTogetherNotice(together: together, topicTitle: topic.isPrivate ? nil : topic.title, knowsTopic: true)
    }
}

/// Saves photos taken during a call in a memory of the signed-in person's (`callPhotoKeeper`). The
/// call's notice opens that memory.
struct CallPhotoKeeping: ViewModifier {
    let userID: UUID?
    let memories: MemoriesViewModel

    @Environment(CallCenter.self) private var callCenter: CallCenter?

    func body(content: Content) -> some View {
        content.task(id: userID) {
            guard userID != nil else {
                callCenter?.keepPhoto = nil
                return
            }
            callCenter?.keepPhoto = { [memories] callID in memories.callPhotoKeeper(callID: callID) }
        }
    }
}
