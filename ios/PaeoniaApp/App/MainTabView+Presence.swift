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
                partnerOpened: presenceModel.partnerOpenedCoupleChat, partnerPeeks: coupleChatPartnerPeekIsWelcome,
                lessons: justUsLessons
            )
            .modifier(CallPhotoKeeping(userID: identity.currentUserID, memories: memoriesViewModel))
            .modifier(CallTogetherSharing(
                openTopic: openTopicKey, openMemory: memoriesPath.last?.memoryID, topics: topicsViewModel,
                rounds: models.topicRounds, presence: presenceModel))
    }

    /// The topic on screen in the Questions tab, if one is.
    private var openTopicKey: String? {
        if case let .topic(key) = questionsPath.last { key } else { nil }
    }

    /// Runs the presence model while the app is in front or a call runs, keeps it told what is on
    /// screen, and opens what the avatar asks for. The model is in the environment for Settings.
    func runningPresence(on content: some View) -> some View {
        showingPartner(on: content)
            .environment(presenceModel)
            // The partner's battery and weather on the Us tab, and "Share my battery" in Settings.
            .environment(models.partnerStatus)
            .task(id: partnerStatusCoupleID) {
                guard let coupleID = partnerStatusCoupleID else { return }
                await models.partnerStatus.run(coupleID: coupleID)
            }
            .task(id: presenceRunKey) { await runPresence(presenceRunKey) }
            .onChange(of: isHere, initial: true) { _, isHere in presenceModel.isHere = isHere }
            .onChange(of: launchIntroComplete && launchLinkOpened, initial: true) { _, hasLaunched in
                presenceModel.hasLaunched = hasLaunched
            }
            .onChange(of: presenceViewer, initial: true) { _, viewer in presenceModel.viewer = viewer }
            // Every presence this phone sends follows the place the partner sees, so none of them says
            // this person is under the call's screen or behind another tab.
            .onChange(of: presenceFront, initial: true) { _, front in PresenceFront.shared.update(front) }
            .onDisappear { PresenceFront.shared.update(.unknown) }
            .onChange(of: unreadPartnerChats, initial: true) { _, chats in presenceModel.unreadChats = chats }
            .onChange(of: partnerLastInAppAt, initial: true) { _, date in presenceModel.lastInAppAt = date }
            .onChange(of: presenceModel.partner, initial: true) { _, partner in
                PartnerPlace.shared.update(partner)
            }
            .onAppear {
                presenceModel.nameTopic = { [topicsViewModel] key in
                    topicsViewModel.topic(key).flatMap { $0.isPrivate ? nil : $0.title }
                }
            }
            // A notification from the partner that arrives while the app is open shows in the avatar.
            .onAppear {
                PaeoniaNotificationRouter.shared.takePartnerNotices(for: presenceModel) { [presenceModel] notice in
                    presenceModel.receiveNow(.update(notice))
                }
            }
            .onDisappear { PaeoniaNotificationRouter.shared.stopTakingPartnerNotices(for: presenceModel) }
            .onChange(of: presenceModel.openRequest) { _, request in
                if request != nil { openPresenceRequest() }
            }
            // The full call screen covers the game, so it says when a game newly needs this person.
            .onChange(of: gamesViewModel.needs) { previous, current in
                let openGame = openGameKind
                guard let news = GameNeed.newlyNeeded(previous: previous, current: current, openGame: openGame)
                else { return }
                presenceModel.gameNeedsYou(news.kind, news.need)
            }
    }

    private func showingPartner(on content: some View) -> some View {
        followingYourTurns(on: announcingPartnerSharing(on: presentingPartnerStatus(on: content)))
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

    /// The avatar says the partner turned location sharing on as the live location state shows it.
    /// The open app drops the push that says the same (`PaeoniaAppDelegate.typesShownOnEveryScreen`).
    private func announcingPartnerSharing(on content: some View) -> some View {
        content.onChange(of: locationViewModel.partnerSharesLocation) { previous, shares in
            if previous == false, shares == true { presenceModel.receive(.startedSharingLocation) }
        }
    }

    /// Tells the model the games where it is this person's turn. Picture in Picture reads them with the
    /// app in the background, where no view's change runs, so it follows the games and not a view.
    private func followingYourTurns(on content: some View) -> some View {
        content.task {
            for await kinds in Observations({ [gamesViewModel] in gamesViewModel.yourTurnKinds }) {
                presenceModel.yourTurnGames = kinds
            }
        }
    }

    /// A short trip to Control Center or a system alert keeps this person here. Leaving for the
    /// background takes them out of the room, and the partner sees them go.
    private var isHere: Bool {
        scenePhase != .background
    }

    private var presenceFront: PresenceFront.State {
        isHere ? .at(presenceModel.ownPlace) : .away
    }

    /// During a call the model keeps following the partner with the app in the background, so
    /// Picture in Picture shows where they are. The partner still sees this person go.
    private var presenceRunKey: PresenceRunKey {
        PresenceRunKey(coupleID: identity.coupleID, follows: isHere || callCenter?.isInCall == true)
    }

    private var partnerStatusCoupleID: UUID? {
        isHere ? identity.coupleID : nil
    }

    private func runPresence(_ key: PresenceRunKey) async {
        guard key.follows, let coupleID = key.coupleID else { return }
        await presenceModel.run(coupleID: coupleID)
    }

    /// The chats where the partner wrote something this person has not read, as the Chats list counts
    /// them, newest first, leaving out the one on screen, which reads it. The thread breaks a tie, so
    /// the order stays put between reads.
    private var unreadPartnerChats: [ThreadChatSubject] {
        chatSummaries.summaries.values
            .filter { $0.subject != visibleChatSubject && chatSummaries.isUnread($0.subject) }
            .sorted {
                ($0.lastMessageAt ?? .distantPast, $0.threadID.uuidString)
                    > ($1.lastMessageAt ?? .distantPast, $1.threadID.uuidString)
            }
            .map(\.subject)
    }

    /// When the partner last left the app, while they are out of it.
    private var partnerLastInAppAt: Date? {
        guard let reading = models.partnerStatus.reading, !reading.partnerInApp else { return nil }
        return reading.partnerLastInAppAt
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
        case .games:
            if let openGameKind { return .game(openGameKind) }
        case .questions:
            if case let .topic(key) = questionsPath.last { return .topic(key) }
        case .memories:
            if let memory = memoriesPath.last { return .memory(memory.memoryID) }
        case .us, .settings:
            break
        }
        return .tab(tab)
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
        case nil:
            break
        }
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
        case let .tab(tab):
            switch tab {
            case .us: widgetDrawingPresented.wrappedValue = false
            case .questions: questionsPath = []
            case .games: gamesPath = []
            case .memories: memoriesPath = []
            case .settings: break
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

/// Saves photos taken during a call in a memory of the signed-in person's (`keepCallPhoto`). The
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
            callCenter?.keepPhoto = { [memories] photo, motion, callID in
                await memories.keepCallPhoto(photo, motion: motion, callID: callID)
            }
        }
    }
}
